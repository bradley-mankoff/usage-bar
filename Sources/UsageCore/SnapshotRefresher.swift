import Foundation
import BarSnapshot

/// The running bar's refresh: it holds the last poll's results, asks the
/// providers no more than once per the config's `refreshSeconds`, and after
/// every refresh writes the Snapshot built from the results it holds to
/// the Snapshot file (`~/.local/state/bars/usage-bar.json`), whole.
///
/// The app drives it on bar-kit's refresh schedule — every 15 seconds
/// while someone is Looking, every 60 otherwise, none while the displays
/// sleep — so between provider polls it writes the same held results
/// again, and only `generatedAt` advances. That keeps the file, and what
/// the status page and pi's footer read from it, no more than about a
/// minute old without asking the providers more than once a minute.
/// Claude's last good result carries through a failed poll, as it does
/// into the menu (see `Claude.keepingLastGood`): the held results, not
/// the latest poll alone, are what the Snapshot is built from.
///
/// The file is written from `UsageSnapshot.encodedData()`, usage-bar's
/// full document including each section's `piProviders`, which pi's
/// footer needs and bar-kit v0.1.0's typed `SnapshotFile.write` cannot
/// carry. bar-kit is adding a public writer for an encoded document
/// (`SnapshotFile.write(encoded:forSource:)`, to be released as v0.1.1);
/// until that ships, this module writes the bytes itself the way
/// bar-kit's writer does: a temporary file beside the Snapshot file,
/// renamed over it whole, so a reader only ever sees a complete file.
/// When v0.1.1 is out, switch to it and delete this write.
///
/// A failed write never stops the held results reaching the caller: it
/// is reported separately in the outcome (see `Outcome.writeError`), so
/// the menu can show what the providers answered even when
/// `~/.local/state/bars` cannot be written, and the next refresh retries
/// the write from the same held results.
///
/// Two refreshes that overlap share one ask of the providers: while an
/// ask is running, a second refresh — the menu's Refresh button tapped
/// during a scheduled ask, say — awaits that same ask instead of
/// starting another. The button's own tap is the one caller that may ask
/// out of turn: `forceAsk` polls even inside `refreshSeconds`, because
/// the once-per-`refreshSeconds` limit binds the schedule, not the
/// person's own tap. A refresh that asks nothing (a rewrite between
/// polls) leaves `lastPolledAt` where it was, so the next ask is still
/// due `refreshSeconds` after the providers were last asked; the menu's
/// "Updated" time is the Snapshot's `generatedAt`, which that rewrite
/// does advance.
public actor SnapshotRefresher {
    /// What one refresh hands back: the held results, the Snapshot built
    /// from them and written to the Snapshot file (see `usageSnapshot`),
    /// when the providers were last asked, and the Snapshot file write's
    /// failure, if it failed — reported here, separately, so it can
    /// never swallow the results.
    public struct Outcome: Sendable {
        public let poll: Poll
        /// The Snapshot built from the held results and written to the
        /// Snapshot file by this refresh — the same value, so a caller
        /// handing it to bar-kit's renderer in memory shows exactly what
        /// the file holds.
        public let usageSnapshot: UsageSnapshot
        public let lastPolledAt: Date?
        public let writeError: Error?
        /// The config this refresh was made with, so a caller holding
        /// settings of its own (the app's store) can publish a reload.
        public let config: Config
    }

    /// The settings in force, replaced when the settings file is reloaded
    /// (see `startWatchingSettingsFile`). Every poll is made with the
    /// config in force at the moment it is asked.
    private var config: Config
    private let snapshotFile: SnapshotFile
    private let poll: @Sendable (Config) async -> Poll
    /// bar-kit's watcher on the settings file, once watching starts; it
    /// sees the file replaced by a rename, as a settings save does.
    private var settingsWatcher: SettingsFileWatcher?

    /// The results the Snapshot is built from: the last poll's, with
    /// Claude's last good result kept through a failed poll.
    private var held = Poll(claude: nil, openCodeGo: nil, openRouter: nil, codexSeats: [])
    /// When the providers were last asked, or nil before the first ask.
    private var lastPolledAt: Date?
    /// The ask currently running, if any: a refresh that arrives while
    /// it runs awaits this task rather than asking the providers again.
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
        poll: @escaping @Sendable (Config) async -> Poll
    ) {
        self.config = config
        self.snapshotFile = snapshotFile
        self.poll = poll
    }

    /// One refresh at `now`: asks the providers when due — the first
    /// refresh always asks, a scheduled refresh asks again once
    /// `refreshSeconds` has passed since the last ask, and a forced
    /// refresh (the menu's Refresh button) asks at once — then writes
    /// the Snapshot built from the held results with `generatedAt` at
    /// `now`. It never throws: the held results and when the providers
    /// were last asked come back either way, and a failed write is
    /// reported in the outcome beside them. While an ask is running,
    /// this refresh awaits that ask and asks nothing itself.
    @discardableResult
    public func refresh(now: Date, forceAsk: Bool = false) async -> Outcome {
        if let inFlightAsk {
            await inFlightAsk.value
        } else if forceAsk
            || lastPolledAt.map({ now.timeIntervalSince($0) >= TimeInterval(config.refreshSeconds) }) ?? true {
            await askProviders(now: now)
        }
        // Not due and no ask running: write the held results again
        // below, with a fresh `generatedAt`, and ask nothing.
        return makeOutcome(now: now)
    }

    /// The outcome of a refresh that has asked whatever it will ask:
    /// the Snapshot built from the held results, written whole, and the
    /// config in force.
    private func makeOutcome(now: Date) -> Outcome {
        let usageSnapshot = SnapshotBuilder.build(config: config, poll: held, now: now)
        var writeError: Error?
        do { try writeWhole(usageSnapshot) } catch { writeError = error }
        return Outcome(poll: held, usageSnapshot: usageSnapshot, lastPolledAt: lastPolledAt, writeError: writeError, config: config)
    }

    /// Reloads the settings from `url`, puts them in force and polls at
    /// once with them, returning that refresh's outcome (its `config` is
    /// the reloaded one). The new settings go in force first, so any
    /// ask that starts from here on is made with them; then the reload
    /// waits until an ask made at or after the swap has completed —
    /// asking unconditionally if none has — rather than joining an ask
    /// that started under the old settings and handing back its answer
    /// under the new settings' name. An ask already running finishes
    /// first, so the poll at once is a fresh ask under the new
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
                // poll at once and the loop ends. A scheduled refresh
                // that intervenes while we wait starts its ask with the
                // new settings either way, because they are already in
                // force.
                await inFlightAsk.value
            } else {
                await askProviders(now: now)
            }
        }
        return makeOutcome(now: now)
    }

    /// Watches the settings file at `url` through bar-kit's watcher: when
    /// it changes — edited in place or replaced by a rename, as
    /// `usage-bar-config set` saves it — the settings are reloaded, the
    /// providers are polled at once with them, and the refresh's outcome
    /// is handed to `onOutcome`, so a caller can publish the new settings
    /// and results. Watching starts at once; the caller keeps the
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

    /// Asks the providers once and folds the answer into the held
    /// results (Claude's last good kept, as everywhere). The ask runs as
    /// a task kept in `inFlightAsk`, so a refresh that arrives while it
    /// runs awaits the same task: `await poll(configAtAsk)` suspends this actor's
    /// task, not the actor, and the next refresh can enter, find the
    /// task, and wait on it instead of asking twice. Setting
    /// `lastPolledAt` any earlier would let a second refresh start a
    /// second ask before the first answered.
    private func askProviders(now: Date) async {
        let configAtAsk = config
        let generationAtAsk = settingsGeneration
        let task = Task {
            let fresh = await self.poll(configAtAsk)
            self.held.claude = Claude.keepingLastGood(self.held.claude, after: fresh.claude)
            self.held.openCodeGo = fresh.openCodeGo
            self.held.openRouter = fresh.openRouter
            self.held.codexSeats = fresh.codexSeats
            self.lastPolledAt = now
            self.lastCompletedAskGeneration = generationAtAsk
            self.inFlightAsk = nil
        }
        inFlightAsk = task
        await task.value
    }

    /// Replaces the Snapshot file whole with the built Snapshot's encoded
    /// document: the state folder is created when missing, the bytes go
    /// to a temporary file beside the Snapshot file, and that file is
    /// renamed over it, leaving no temporary behind. See the type's note
    /// on bar-kit v0.1.1's forthcoming encoded writer.
    private func writeWhole(_ usageSnapshot: UsageSnapshot) throws {
        let destination = snapshotFile.url(forSource: usageSnapshot.snapshot.source)
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(
            ".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try usageSnapshot.encodedData().write(to: temporary, options: [.withoutOverwriting])
        guard rename(temporary.path, destination.path) == 0 else {
            let failure = Int(errno)
            throw NSError(domain: NSPOSIXErrorDomain, code: failure)
        }
    }
}
