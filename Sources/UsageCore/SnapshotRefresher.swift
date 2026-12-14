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
/// polls) leaves `lastPolledAt` where it was, so what the menu calls
/// "Updated" is when the providers were last asked, never when the file
/// was last rewritten.
public actor SnapshotRefresher {
    /// What one refresh hands back: the held results for the menu, when
    /// the providers were last asked, and the Snapshot file write's
    /// failure, if it failed — reported here, separately, so it can
    /// never swallow the results.
    public struct Outcome: Sendable {
        public let poll: Poll
        public let lastPolledAt: Date?
        public let writeError: Error?
    }

    private let config: Config
    private let snapshotFile: SnapshotFile
    private let poll: @Sendable () async -> Poll

    /// The results the Snapshot is built from: the last poll's, with
    /// Claude's last good result kept through a failed poll.
    private var held = Poll(claude: nil, openCodeGo: nil, openRouter: nil, codexSeats: [])
    /// When the providers were last asked, or nil before the first ask.
    private var lastPolledAt: Date?
    /// The ask currently running, if any: a refresh that arrives while
    /// it runs awaits this task rather than asking the providers again.
    private var inFlightAsk: Task<Void, Never>?

    public init(
        config: Config,
        snapshotFile: SnapshotFile = SnapshotFile(),
        poll: @escaping @Sendable () async -> Poll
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
        let usageSnapshot = SnapshotBuilder.build(config: config, poll: held, now: now)
        var writeError: Error?
        do { try writeWhole(usageSnapshot) } catch { writeError = error }
        return Outcome(poll: held, lastPolledAt: lastPolledAt, writeError: writeError)
    }

    /// Asks the providers once and folds the answer into the held
    /// results (Claude's last good kept, as everywhere). The ask runs as
    /// a task kept in `inFlightAsk`, so a refresh that arrives while it
    /// runs awaits the same task: `await poll()` suspends this actor's
    /// task, not the actor, and the next refresh can enter, find the
    /// task, and wait on it instead of asking twice. Setting
    /// `lastPolledAt` any earlier would let a second refresh start a
    /// second ask before the first answered.
    private func askProviders(now: Date) async {
        let task = Task {
            let fresh = await self.poll()
            self.held.claude = Claude.keepingLastGood(self.held.claude, after: fresh.claude)
            self.held.openCodeGo = fresh.openCodeGo
            self.held.openRouter = fresh.openRouter
            self.held.codexSeats = fresh.codexSeats
            self.lastPolledAt = now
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
