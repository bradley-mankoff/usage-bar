import Foundation
import BarSnapshot

/// The running bar's refresh: it holds the last reader answer, asks the
/// reader no more than once per the config's `refreshSeconds`, and after
/// every refresh writes the Snapshot built from what it holds to
/// the Snapshot file (`~/.local/state/bars/usage-bar.json`), whole.
///
/// The app drives it on bar-kit's refresh schedule — every 15 seconds
/// while someone is Looking, every 60 otherwise, none while the displays
/// sleep — so between asks it writes the same held answer again, and
/// only `generatedAt` advances. That keeps the file, and what the status
/// page and pi's footer read from it, no more than about a minute old
/// without asking the reader more than once a minute. When an ask fails
/// after an earlier good one, the held answer stays and the failure
/// stands first in the Snapshot above it: the held answer and error,
/// not the latest ask alone, are what the Snapshot is built from.
///
/// The file is written from `UsageSnapshot.encodedData()`, usage-bar's
/// full document including each section's `piProviders`, which pi's
/// footer needs and bar-kit's typed `SnapshotFile.write(_:)` cannot
/// carry. It goes through bar-kit's `SnapshotFile.write(encoded:forSource:)`
/// (bar-kit v0.1.1 and later), which checks the bytes are a Snapshot for
/// this Source and replaces the file whole, so a reader only ever sees a
/// complete file. This module has no writer of its own for the file.
///
/// A failed write never stops the held answer reaching the caller: it
/// is reported separately in the outcome (see `Outcome.writeError`), so
/// the menu can show what the reader answered even when
/// `~/.local/state/bars` cannot be written, and the next refresh retries
/// the write from the same held answer.
///
/// Two refreshes that overlap share one ask of the reader: while an
/// ask is running, a second refresh — the menu's Refresh button tapped
/// during a scheduled ask, say — awaits that same ask instead of
/// starting another. The button's own tap is the one caller that may ask
/// out of turn: `forceAsk` asks even inside `refreshSeconds`, and asks
/// with a refresh (`--refresh` to the reader), because the
/// once-per-`refreshSeconds` limit binds the schedule, not the
/// person's own tap, and a scheduled ask never asks with a refresh.
/// A refresh that asks nothing (a rewrite between asks) leaves
/// `lastPolledAt` where it was, so the next ask is still
/// due `refreshSeconds` after the reader was last asked; the menu's
/// "Updated" time is the Snapshot's `generatedAt`, which that rewrite
/// does advance.
public actor SnapshotRefresher {
    /// What one refresh hands back: the held answer and the last ask's
    /// failure, if it failed, the Snapshot built from them and written
    /// to the Snapshot file (see `usageSnapshot`), when the reader was
    /// last asked, and the Snapshot file write's failure, if it failed —
    /// reported here, separately, so it can never swallow the answer.
    public struct Outcome: Sendable {
        public let answer: PiChainsAnswer?
        public let readerError: PiChainsReaderError?
        /// The Snapshot built from what is held and written to the
        /// Snapshot file by this refresh — the same value, so a caller
        /// handing it to bar-kit's renderer in memory shows exactly what
        /// the file holds.
        public let usageSnapshot: UsageSnapshot
        public let lastPolledAt: Date?
        public let writeError: Error?
    }

    /// The settings in force, replaced when the settings file is reloaded
    /// (see `startWatchingSettingsFile`). Every ask is made with the
    /// config in force at the moment it is asked, and with a refresh
    /// only when the menu's Refresh button asked for it.
    private var config: Config
    private let snapshotFile: SnapshotFile
    private let fetch: @Sendable (Config, Bool) async -> Result<PiChainsAnswer, PiChainsReaderError>
    /// bar-kit's watcher on the settings file, once watching starts; it
    /// sees the file replaced by a rename, as a settings save does.
    private var settingsWatcher: SettingsFileWatcher?

    /// The last decoded answer, kept through a later failed ask so its
    /// cards stay under that ask's notice.
    private var heldAnswer: PiChainsAnswer?
    /// Why the reader could last not be asked, or nil when it last
    /// answered (or has not been asked yet).
    private var heldReaderError: PiChainsReaderError?
    /// When the reader was last asked, good ask or bad, or nil before
    /// the first ask.
    private var lastPolledAt: Date?
    /// The ask currently running, if any: a refresh that arrives while
    /// it runs awaits this task rather than asking the reader again.
    private var inFlightAsk: Task<Void, Never>?
    /// Bumped every time the settings are swapped in, so an ask can be
    /// told apart from the settings it was made with: a reload waits
    /// until an ask made at or after its swap has completed, never
    /// settling for joining an ask that started under the old settings.
    private var settingsGeneration = 0
    /// The generation of the last ask that completed.
    private var lastCompletedAskGeneration = 0

    public init(
        config: Config,
        snapshotFile: SnapshotFile = SnapshotFile(),
        fetch: @escaping @Sendable (Config, Bool) async -> Result<PiChainsAnswer, PiChainsReaderError> = { config, refresh in
            await PiChainsReader().answer(config: config, refresh: refresh)
        }
    ) {
        self.config = config
        self.snapshotFile = snapshotFile
        self.fetch = fetch
    }

    /// One refresh at `now`: asks the reader when due — the first
    /// refresh always asks, a scheduled refresh asks again once
    /// `refreshSeconds` has passed since the last ask, and a forced
    /// refresh (the menu's Refresh button) asks at once with a refresh —
    /// then writes the Snapshot built from what is held with
    /// `generatedAt` at `now`. It never throws: the held answer, the
    /// last ask's failure and when the reader was last asked come back
    /// either way, and a failed write is reported in the outcome beside
    /// them. While an ask is running, this refresh awaits that ask and
    /// asks nothing itself.
    @discardableResult
    public func refresh(now: Date, forceAsk: Bool = false) async -> Outcome {
        if let inFlightAsk {
            await inFlightAsk.value
        } else if forceAsk
            || lastPolledAt.map({ now.timeIntervalSince($0) >= TimeInterval(config.refreshSeconds) }) ?? true {
            await askProviders(now: now, refresh: forceAsk)
        }
        // Not due and no ask running: write what is held again
        // below, with a fresh `generatedAt`, and ask nothing.
        return makeOutcome(now: now)
    }

    /// The outcome of a refresh that has asked whatever it will ask: the
    /// Snapshot built from what is held, replacing the Snapshot file
    /// whole through bar-kit's writer, which creates the state folder when
    /// missing and leaves no temporary file behind (see the type's note). A
    /// refusal or a failed write is reported in the outcome, not thrown.
    private func makeOutcome(now: Date) -> Outcome {
        let usageSnapshot = SnapshotBuilder.build(
            config: config, answer: heldAnswer, readerError: heldReaderError, now: now)
        var writeError: Error?
        do {
            try snapshotFile.write(
                encoded: usageSnapshot.encodedData(),
                forSource: usageSnapshot.snapshot.source
            )
        } catch { writeError = error }
        return Outcome(answer: heldAnswer, readerError: heldReaderError, usageSnapshot: usageSnapshot, lastPolledAt: lastPolledAt, writeError: writeError)
    }

    /// Reloads the settings from `url`, puts them in force and asks at
    /// once with them, returning that refresh's outcome, whose Snapshot
    /// carries the reloaded settings' refresh interval. The new settings go
    /// in force first, so any ask that starts from here on is made with
    /// them; then the reload
    /// waits until an ask made at or after the swap has completed —
    /// asking unconditionally if none has — rather than joining an ask
    /// that started under the old settings and handing back its answer
    /// under the new settings' name. An ask already running finishes
    /// first, so the ask at once is a fresh ask under the new
    /// settings, never the old ask's answer under a new name.
    @discardableResult
    public func reloadSettings(from url: URL, now: Date) async -> Outcome {
        config = Config.load(from: url)
        settingsGeneration += 1
        let generation = settingsGeneration
        while lastCompletedAskGeneration < generation {
            if let inFlightAsk {
                // An ask is running: await it, then loop. If it started
                // before the swap, the loop asks again with the new
                // settings; if it started after, its completion is the
                // ask at once and the loop ends. A scheduled refresh
                // that intervenes while we wait starts its ask with the
                // new settings either way, because they are already in
                // force.
                await inFlightAsk.value
            } else {
                await askProviders(now: now, refresh: false)
            }
        }
        return makeOutcome(now: now)
    }

    /// Watches the settings file at `url` through bar-kit's watcher: when
    /// it changes — edited in place or replaced by a rename, as
    /// `usage-bar-config set` saves it — the settings are reloaded, the
    /// reader is asked at once with them, and the refresh's outcome
    /// is handed to `onOutcome`, so a caller can publish the Snapshot
    /// the refresh built. Watching starts at once; the caller keeps the
    /// refresher alive for as long as it wants changes noticed.
    public func startWatchingSettingsFile(
        _ url: URL,
        now: @escaping @Sendable () -> Date,
        onOutcome: @escaping @Sendable (Outcome) async -> Void
    ) {
        let watcher = SettingsFileWatcher(settingsFile: url) { [weak self] in
            Task { [weak self] in
                guard let self else { return }
                let outcome = await self.reloadSettings(from: url, now: now())
                await onOutcome(outcome)
            }
        }
        settingsWatcher = watcher
        watcher.start()
    }

    /// Asks the reader once and folds the outcome into what is held: a
    /// decoded answer replaces the held one and clears the held error,
    /// and a failure keeps the held answer and holds its error instead.
    /// The ask runs as a task kept in `inFlightAsk`, so a refresh that
    /// arrives while it runs awaits the same task: `await fetch(...)`
    /// suspends this actor's task, not the actor, and the next refresh
    /// can enter, find the task, and wait on it instead of asking twice.
    /// Setting `lastPolledAt` any earlier would let a second refresh
    /// start a second ask before the first answered.
    private func askProviders(now: Date, refresh: Bool) async {
        let configAtAsk = config
        let generationAtAsk = settingsGeneration
        let task = Task {
            switch await self.fetch(configAtAsk, refresh) {
            case .success(let fresh):
                self.heldAnswer = fresh
                self.heldReaderError = nil
            case .failure(let error):
                self.heldReaderError = error
            }
            self.lastPolledAt = now
            self.lastCompletedAskGeneration = generationAtAsk
            self.inFlightAsk = nil
        }
        inFlightAsk = task
        await task.value
    }
}
