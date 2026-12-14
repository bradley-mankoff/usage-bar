import Foundation
import SwiftUI
import AppKit
import UsageCore
import BarSnapshot

/// A boolean a @Sendable schedule reading can take from any thread:
/// bar-kit's `RefreshSchedule` reads its Popup-open and displays-asleep
/// signals off the main actor, while the menu and the workspace notices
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
    /// What the bar shows and where it reads from. Replaced when the
    /// settings file changes under the running app (see the watcher in
    /// `init`), so a saved change shows within seconds, with no restart.
    @Published var config: Config
    /// The last successful Claude result, or nil until the first success. A
    /// failed poll leaves it alone (see `Claude.keepingLastGood`), so the
    /// dropdown card and menu bar keep the last good numbers. A present
    /// Result always renders.
    @Published var claude: Result<SubscriptionUsage, Error>?
    @Published var openCodeGo: Result<SubscriptionUsage, Error>?
    @Published var openRouter: Result<OpenRouter.Credits, Error>?
    /// One entry per Codex seat on this machine, labeled by its login email.
    @Published var codexSeats: [SeatPoll] = []
    @Published var firstFetchDone = false
    @Published var lastUpdated: Date?

    /// The running bar's refresh: holds the poll results, asks the
    /// providers no more than once per `refreshSeconds`, and writes the
    /// Snapshot file after every refresh (see `SnapshotRefresher`).
    private let refresher: SnapshotRefresher
    /// Whether the menu is open, set by the menu itself appearing and
    /// disappearing: one half of bar-kit's Looking signal.
    private let menuOpen = LockedFlag()
    /// Whether the displays are asleep, from the workspace notices: while
    /// they sleep the schedule refreshes not at all.
    private let displaysAsleep = LockedFlag()
    private var scheduleTask: Task<Void, Never>?

    init(
        config: Config = Config.load(),
        settingsFile: URL = Config.defaultPath,
        snapshotFile: SnapshotFile = SnapshotFile()
    ) {
        self.config = config
        let refresher = SnapshotRefresher(
            config: config, snapshotFile: snapshotFile,
            poll: { await Refresh.poll(config: $0) }
        )
        self.refresher = refresher
        // A settings change saved from outside the menu (`usage-bar-config
        // set`) replaces the settings file by a rename; the refresher
        // watches for that through bar-kit, reloads, polls at once with
        // the new settings and hands back the outcome applied below.
        Task {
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
        // someone is Looking (the menu open, or the status page's wanted
        // marker under a minute old, which the schedule reads itself),
        // every 60 otherwise, and none while the displays sleep. What a
        // refresh asks the providers is the refresher's affair: no more
        // than once per `refreshSeconds`, writing the same results again
        // in between so the Snapshot file's generatedAt stays fresh.
        let menuOpen = self.menuOpen
        let schedule = RefreshSchedule(
            source: "usage-bar",
            snapshotFile: snapshotFile,
            now: { Date() },
            popupOpen: { menuOpen.value },
            displaysAsleep: { displaysAsleep.value }
        )
        scheduleTask = Task { [weak self] in
            try? await schedule.run { [weak self] in
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    /// The menu appeared or went away, so the schedule knows whether
    /// someone is Looking here.
    func setMenuOpen(_ open: Bool) {
        menuOpen.set(open)
    }

    /// The dropdown's cards, in config order, then the config's links.
    var cards: [Card] {
        config.cards(codexSeats: codexSeats.map(\.email))
    }

    /// The configured provider's windows come from that provider's result, so
    /// no other provider can change the text.
    var barLabel: String {
        MenuBarLabel.text(
            provider: config.menuBar,
            windows: menuBarWindows,
            firstFetchDone: firstFetchDone
        )
    }

    private var menuBarWindows: [UsageWindow]? {
        switch config.menuBar {
        case .claude:
            guard case .success(let usage)? = claude else { return nil }
            return usage.windows
        case .openCodeGo:
            guard case .success(let usage)? = openCodeGo else { return nil }
            return usage.windows
        case .codex:
            guard let result = codexSeats.first?.result, case .success(let usage) = result else {
                return nil
            }
            return usage.windows
        case .openRouter:
            guard case .success(let credits)? = openRouter, let window = credits.window else {
                return nil
            }
            return [window]
        }
    }

    /// One scheduled refresh: the refresher asks the providers if due,
    /// writes the Snapshot file either way, and hands back the results it
    /// holds for the menu. The held results always reach the menu — a
    /// failed Snapshot file write is only reported on standard error
    /// beside them, and the next refresh retries the write from the same
    /// held results. `lastUpdated` is when the providers were last
    /// asked, never when the file was rewritten, so a rewrite between
    /// polls cannot make the footer claim a freshness nothing fetched.
    /// The menu's Refresh button calls this with `forceAsk: true`: the
    /// person's own tap asks the providers at once, even inside
    /// `refreshSeconds` (the limit binds the schedule, not the tap).
    func refresh(forceAsk: Bool = false) async {
        let outcome = await refresher.refresh(now: Date(), forceAsk: forceAsk)
        apply(outcome)
    }

    /// Puts one refresh's outcome — its settings, held results and when
    /// the providers were last asked — in front of the menu. A reload
    /// refresh (the settings file changed) arrives here the same way a
    /// scheduled one does, so the menu never shows old settings with new
    /// numbers or the reverse.
    private func apply(_ outcome: SnapshotRefresher.Outcome) {
        config = outcome.config
        claude = outcome.poll.claude
        openCodeGo = outcome.poll.openCodeGo
        openRouter = outcome.poll.openRouter
        codexSeats = outcome.poll.codexSeats
        lastUpdated = outcome.lastPolledAt
        firstFetchDone = true
        if let error = outcome.writeError {
            FileHandle.standardError.write(
                Data("usage-bar: could not save the Snapshot file: \(error.localizedDescription)\n".utf8)
            )
        }
    }
}
