import Foundation
import SwiftUI
import AppKit
import Combine
import UsageCore
import BarSnapshot
import BarKitUI

/// A boolean a @Sendable schedule reading can take from any thread:
/// bar-kit's `RefreshSchedule` reads its Popup-open and displays-asleep
/// signals off the main actor, while the Popup and the workspace notices
/// that set them run on it.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    init(_ flag: Bool = false) { self.flag = flag }

    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func set(_ newValue: Bool) {
        lock.lock(); defer { lock.unlock() }
        flag = newValue
    }
}

@MainActor
final class UsageStore: ObservableObject {
    /// bar-kit's model object, handed the Snapshot each refresh builds
    /// in memory (see `apply`). The app's Label and Popup are bar-kit's
    /// views over this model (`BarLabelView`, `BarPopupView`), so the
    /// menu draws exactly the Snapshot the refresher wrote to the
    /// Snapshot file. Usage-bar's Snapshot carries no button or reply
    /// Actions for a handler to perform — its link cards are a `links`
    /// section the Popup opens itself — so the model needs no Action
    /// handler; a link Action, if one ever appears, opens its address
    /// through the model's open-URL edge, the default browser here.
    let model: BarSnapshotModel

    /// The running bar's refresh: holds the last reader answer, asks
    /// the reader no more than once per `refreshSeconds`, and writes the
    /// Snapshot file after every refresh (see `SnapshotRefresher`).
    private let refresher: SnapshotRefresher
    /// Whether the Popup is open, mirrored from the model bar-kit's
    /// Popup view publishes to: one half of bar-kit's Looking signal.
    private let popupOpen = LockedFlag()
    private var popupOpenCancellable: AnyCancellable?
    /// Whether the displays are asleep, from the workspace notices: while
    /// they sleep the schedule refreshes not at all.
    private let displaysAsleep = LockedFlag()
    private var scheduleTask: Task<Void, Never>?

    /// The app's store. `fetch` is the reader ask, through the
    /// refresher; `model` is where each refresh's Snapshot goes. The app
    /// passes neither and starts the settings watcher and the refresh
    /// schedule at once; a test passes its own fetch and model and
    /// `startsAutomatically: false`, then drives `refresh` itself.
    init(
        config: Config = Config.load(),
        settingsFile: URL = Config.defaultPath,
        snapshotFile: SnapshotFile = SnapshotFile(),
        fetch: @escaping @Sendable (Config, Bool) async -> Result<PiChainsAnswer, PiChainsReaderError> = { config, refresh in
            await PiChainsReader().answer(config: config, refresh: refresh)
        },
        model: BarSnapshotModel? = nil,
        startsAutomatically: Bool = true
    ) {
        // Seed the model before the menu bar shows, so the label is
        // the ellipsis from launch instead of a blank item while the
        // first refresh runs — which can take a while, and cannot run
        // at all while the displays sleep. A model a caller already
        // seeded keeps its own first Snapshot.
        let startingSnapshot = SnapshotBuilder.buildBeforeFirstPoll(
            config: config, now: Date()
        ).snapshot
        let model = model ?? BarSnapshotModel(
            snapshot: startingSnapshot,
            openURL: { NSWorkspace.shared.open($0) }
        )
        if model.snapshot == nil {
            model.setSnapshot(startingSnapshot)
        }
        self.model = model
        let refresher = SnapshotRefresher(
            config: config, snapshotFile: snapshotFile, fetch: fetch
        )
        self.refresher = refresher

        let popupOpen = self.popupOpen
        popupOpenCancellable = model.$isPopupOpen.sink { popupOpen.set($0) }

        guard startsAutomatically else { return }

        // A settings change saved from outside the menu (`usage-bar-config
        // set`) replaces the settings file by a rename; the refresher
        // watches for that through bar-kit, reloads, asks at once with
        // the new settings and hands back the outcome applied below.
        // [weak self] is needed here, not only in the inner closure:
        // the Task captures self implicitly for the whole closure, so
        // without it the Task — which lives as long as the watcher runs —
        // would hold the store strongly for that long.
        Task { [weak self] in
            await refresher.startWatchingSettingsFile(settingsFile, now: { Date() }) { [weak self] outcome in
                guard let self else { return }
                await self.apply(outcome)
            }
        }

        let center = NSWorkspace.shared.notificationCenter
        let displaysAsleep = self.displaysAsleep
        center.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil
        ) { _ in displaysAsleep.set(true) }
        center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil
        ) { _ in displaysAsleep.set(false) }

        // Bar-kit's schedule owns the waiting: every 15 seconds while
        // someone is Looking (the Popup open, published by bar-kit's
        // Popup view to the model and mirrored above, or the status
        // page's wanted marker under a minute old, which the schedule
        // reads itself), every 60 otherwise, and none while the displays
        // sleep. What a refresh asks the reader is the refresher's
        // affair: no more than once per `refreshSeconds`, writing the
        // same held answer again in between so the Snapshot file's
        // generatedAt stays fresh.
        let schedule = RefreshSchedule(
            source: "usage-bar",
            snapshotFile: snapshotFile,
            now: { Date() },
            popupOpen: { popupOpen.value },
            displaysAsleep: { displaysAsleep.value }
        )
        scheduleTask = Task { [weak self] in
            try? await schedule.run { [weak self] in
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    /// One refresh: the refresher asks the reader if due, writes the
    /// Snapshot file either way, and hands back the Snapshot it built
    /// from what it holds, which `apply` gives to bar-kit's model. A
    /// failed Snapshot file write is only reported on standard error
    /// beside it, and the next refresh retries the write from the same
    /// held answer, so the menu still shows what the reader answered.
    /// The Popup's Refresh button calls this with `forceAsk: true`: the
    /// person's own tap asks the reader at once, with a refresh, even
    /// inside `refreshSeconds` (the limit binds the schedule, not the tap).
    func refresh(forceAsk: Bool = false) async {
        let outcome = await refresher.refresh(now: Date(), forceAsk: forceAsk)
        apply(outcome)
    }

    /// Puts one refresh's outcome in front of the menu: the Snapshot it
    /// built and wrote goes to bar-kit's model in memory, so the Label
    /// and Popup draw that value. No other state is kept for drawing —
    /// bar-kit's views render the Snapshot itself, including its
    /// "Updated" time from `generatedAt`. A reload refresh (the settings
    /// file changed) arrives here the same way a scheduled one does.
    private func apply(_ outcome: SnapshotRefresher.Outcome) {
        model.setSnapshot(outcome.usageSnapshot.snapshot)
        if let error = outcome.writeError {
            FileHandle.standardError.write(
                Data("usage-bar: could not save the Snapshot file: \(error.localizedDescription)\n".utf8)
            )
        }
    }
}
