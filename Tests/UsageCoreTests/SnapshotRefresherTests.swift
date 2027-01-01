import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The running bar's refresh seam: the refresher holds the last reader
/// answer, asks the reader no more than once per `refreshSeconds`, and
/// after every refresh replaces the Snapshot file whole with the Snapshot
/// built from what it holds, so the file's `generatedAt` stays fresh
/// while a failed ask keeps the earlier answer under its notice.
/// A temporary home folder stands in for `~/.local/state/bars`, a counting
/// stub stands in for the reader (the system's edge), and a fake clock
/// stands in for time: sleeping on bar-kit's schedule advances it.
final class SnapshotRefresherTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private var home: URL!
    private var snapshotFile: SnapshotFile!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-refresher-\(UUID().uuidString)", isDirectory: true)
        snapshotFile = SnapshotFile(homeDirectory: home)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    // MARK: - The Snapshot file after every refresh

    func testRefreshWritesTheSnapshotBuiltFromHeldResultsToTheSnapshotFile() async throws {
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)

        let outcome = await refresher.refresh(now: start)
        XCTAssertNil(outcome.writeError)
        XCTAssertEqual(outcome.lastPolledAt, start)

        let url = snapshotFile.url(forSource: "usage-bar")
        XCTAssertEqual(url.path, home.path + "/.local/state/bars/usage-bar.json")
        let decoded = try Snapshot.decode(Data(contentsOf: url))
        XCTAssertEqual(decoded.source, "usage-bar")
        XCTAssertEqual(decoded.generatedAt, start)
        XCTAssertEqual(decoded.label.text, "12% \u{00B7} 40%")
        let meters = decoded.sections.compactMap { section -> MetersSection? in
            if case .meters(let meters) = section { return meters }
            return nil
        }
        XCTAssertEqual(meters.map(\.id), ["claude"])
        XCTAssertEqual(meters.first?.items.map(\.value.text), ["12% used", "40% used"])
    }

    func testRefreshWritesPiProvidersIntoTheSnapshotFileDocument() async throws {
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)
        _ = await refresher.refresh(now: start)

        // The file is usage-bar's full document, piProviders included, even
        // though bar-kit's typed Snapshot carries no such field.
        let url = snapshotFile.url(forSource: "usage-bar")
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let sections = try XCTUnwrap(root["sections"] as? [[String: Any]])
        XCTAssertEqual(sections.first?["piProviders"] as? [String], ["anthropic", "claude-bridge"])
    }

    func testRefreshReplacesTheSnapshotFileWholeLeavingNoTemporaryFile() async throws {
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)
        _ = await refresher.refresh(now: start)

        // Replaced whole: exactly the one file, no temporary left beside it.
        let folder = try FileManager.default.contentsOfDirectory(atPath: snapshotFile.stateDirectory.path)
        XCTAssertEqual(folder, ["usage-bar.json"])
    }

    func testARefreshWhoseReaderAskFailsKeepsTheEarlierCardsWithARedNoticeFirst() async throws {
        let stub = FetchStub(results: [
            .success(answer(claudeFraction: 0.12, weeklyFraction: 0.40)),
            .failure(.couldNotRun),
        ])
        let refresher = makeRefresher(stub: stub)

        _ = await refresher.refresh(now: start)
        _ = await refresher.refresh(now: start.addingTimeInterval(60))

        XCTAssertEqual(stub.count, 2)
        let folder = try FileManager.default.contentsOfDirectory(atPath: snapshotFile.stateDirectory.path)
        XCTAssertEqual(folder, ["usage-bar.json"], "the second write replaced the first whole, leaving no temporary behind")
        let decoded = try Snapshot.decode(Data(contentsOf: snapshotFile.url(forSource: "usage-bar")))
        XCTAssertEqual(decoded.generatedAt, start.addingTimeInterval(60))
        XCTAssertEqual(decoded.label.text, "12% \u{00B7} 40%")
        guard case .notice(let notice) = decoded.sections.first else {
            return XCTFail("expected the pi-chains notice first, got \(decoded.sections.first?.kind.rawValue ?? "none")")
        }
        XCTAssertEqual(notice.id, "pi-chains")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "usage-bar could not get its numbers from pi-chains")
        let meters = decoded.sections.compactMap { section -> MetersSection? in
            if case .meters(let meters) = section { return meters }
            return nil
        }
        XCTAssertEqual(meters.map(\.id), ["claude"], "the earlier good cards stay under the notice")
    }

    func testTheNoticeIsGoneAtTheFirstRefreshAfterTheReaderAnswers() async throws {
        let stub = FetchStub(results: [
            .failure(.missingPiChains),
            .success(answer(claudeFraction: 0.12, weeklyFraction: 0.40)),
        ])
        let refresher = makeRefresher(stub: stub)

        let failed = await refresher.refresh(now: start)
        XCTAssertEqual(failed.readerError, .missingPiChains)
        XCTAssertEqual(failed.usageSnapshot.snapshot.sections.first?.id, "pi-chains")

        let answered = await refresher.refresh(now: start.addingTimeInterval(60))

        XCTAssertNil(answered.readerError)
        XCTAssertNotNil(answered.answer)
        XCTAssertFalse(
            answered.usageSnapshot.snapshot.sections.contains { $0.id == "pi-chains" },
            "the notice goes at the first refresh after the reader answers")
        let decoded = try Snapshot.decode(Data(contentsOf: snapshotFile.url(forSource: "usage-bar")))
        XCTAssertEqual(decoded.sections.map { $0.id ?? "" }, ["claude"])
    }

    // MARK: - Throttling on bar-kit's Looking schedule

    func testOnTheFifteenSecondLookingScheduleReaderIsAskedOncePerRefreshSeconds() async throws {
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)
        let clock = FakeClock(start: start, horizon: 61)
        let schedule = RefreshSchedule(
            source: "usage-bar",
            snapshotFile: snapshotFile,
            now: { clock.date },
            popupOpen: { true },
            displaysAsleep: { false },
            sleep: { try clock.sleep(seconds: $0) }
        )
        // Each scheduled refresh writes the file; read its generatedAt back
        // through the file, the way the status page does.
        let generatedAts = Locked<[Date]>([])
        do {
            try await schedule.run {
                _ = await refresher.refresh(now: clock.date)
                let decoded = try? Snapshot.decode(
                    Data(contentsOf: self.snapshotFile.url(forSource: "usage-bar"))
                )
                if let decoded { generatedAts.mutate { $0.append(decoded.generatedAt) } }
            }
        } catch is CancellationError {
            // The fake clock passed its horizon, as intended.
        }

        XCTAssertEqual(stub.count, 2, "asked at 0s and again at 60s, never in between")
        XCTAssertEqual(stub.refreshFlags, [false, false],
                       "a scheduled ask never passes a refresh to the reader")
        XCTAssertEqual(
            generatedAts.value.map { $0.timeIntervalSince(start) },
            [0, 15, 30, 45, 60],
            "every 15-second Looking refresh rewrites the file with a fresh generatedAt"
        )
    }

    // MARK: - A failed write, a forced ask, and overlapping refreshes

    func testAFailedSnapshotFileWriteStillHandsBackTheHeldAnswer() async throws {
        // ~/.local/state is a plain file, so the bars folder under it
        // cannot be created and the Snapshot file cannot be written.
        let stateFolder = home.appendingPathComponent(".local/state", isDirectory: true)
        try FileManager.default.createDirectory(
            at: stateFolder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: stateFolder)
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)

        let outcome = await refresher.refresh(now: start)

        XCTAssertNotNil(outcome.writeError, "the failed write is reported separately")
        XCTAssertEqual(outcome.lastPolledAt, start)
        let held = try XCTUnwrap(outcome.answer)
        XCTAssertNil(outcome.readerError)
        XCTAssertEqual(held.logins.first?.windows.first?.usedFraction, 0.12,
                       "the menu still gets the reader's answer when the file cannot be written")
    }

    func testAGoodCheckTakesTheAgeAwayAtTheNextRefresh() async throws {
        let stub = FetchStub(results: [
            .success(answer(claudeFraction: 0.12, weeklyFraction: 0.40, checkedAt: start)),
            .failure(.couldNotRun),
            .success(answer(claudeFraction: 0.12, weeklyFraction: 0.40, checkedAt: start.addingTimeInterval(540))),
        ])
        let refresher = makeRefresher(stub: stub)

        let fresh = await refresher.refresh(now: start)
        XCTAssertEqual(metersSubtitle(fresh), "Max")

        // Eight minutes on, the reader could not be asked: the held card
        // stays under the notice and says its numbers are 8m old.
        let stale = await refresher.refresh(now: start.addingTimeInterval(480))
        XCTAssertEqual(metersSubtitle(stale), "Max \u{00B7} 8m old")

        // The next good check renews the numbers, and the age goes away.
        let renewed = await refresher.refresh(now: start.addingTimeInterval(540))
        XCTAssertNil(renewed.readerError)
        XCTAssertEqual(metersSubtitle(renewed), "Max")
    }

    func testAFifteenSecondRewriteDoesNotMoveWhenTheProvidersWereLastAsked() async throws {
        let stub = FetchStub(results: [.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40))])
        let refresher = makeRefresher(stub: stub)
        _ = await refresher.refresh(now: start)

        let rewritten = await refresher.refresh(now: start.addingTimeInterval(15))

        XCTAssertEqual(stub.count, 1)
        XCTAssertEqual(rewritten.lastPolledAt, start,
                       "a rewrite that asks nothing must not move the Updated time")
        let decoded = try Snapshot.decode(Data(contentsOf: snapshotFile.url(forSource: "usage-bar")))
        XCTAssertEqual(decoded.generatedAt, start.addingTimeInterval(15),
                       "the file still gets a fresh generatedAt")
    }

    func testAForcedRefreshAsksTheReaderAgainWithinRefreshSecondsWithARefresh() async throws {
        let stub = FetchStub(results: [
            .success(answer(claudeFraction: 0.12, weeklyFraction: 0.40)),
            .success(answer(claudeFraction: 0.50, weeklyFraction: 0.80)),
        ])
        let refresher = makeRefresher(stub: stub)
        _ = await refresher.refresh(now: start)

        let forced = await refresher.refresh(now: start.addingTimeInterval(15), forceAsk: true)

        XCTAssertEqual(stub.count, 2)
        XCTAssertEqual(stub.refreshFlags, [false, true],
                       "the schedule asks without a refresh and the Refresh button with one")
        XCTAssertEqual(forced.lastPolledAt, start.addingTimeInterval(15))
        let held = try XCTUnwrap(forced.answer)
        XCTAssertEqual(held.logins.first?.windows.first?.usedFraction, 0.50)
    }

    func testOverlappingRefreshesShareOneAskOfTheReader() async throws {
        let gated = GatedFetch()
        let config = Config(
            providers: [.claude], menuBar: .claude,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: 60, links: []
        )
        let refresher = SnapshotRefresher(
            config: config, snapshotFile: snapshotFile,
            fetch: { config, refresh in await gated.fetch(config, refresh: refresh) })
        let first = Task { await refresher.refresh(now: start) }
        for _ in 0..<1000 where gated.count == 0 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(gated.count, 1, "the first refresh asked the providers")

        // The Refresh button tapped while that ask is still running.
        let second = Task {
            await refresher.refresh(now: start.addingTimeInterval(5), forceAsk: true)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        gated.release(.success(answer(claudeFraction: 0.12, weeklyFraction: 0.40)))

        let firstOutcome = await first.value
        let secondOutcome = await second.value
        XCTAssertEqual(gated.count, 1, "the tap awaited the running ask instead of asking again")
        XCTAssertEqual(try XCTUnwrap(firstOutcome.answer).logins.first?.windows.first?.usedFraction, 0.12)
        XCTAssertEqual(try XCTUnwrap(secondOutcome.answer).logins.first?.windows.first?.usedFraction, 0.12)
    }

    // MARK: - Fixtures

    private func makeRefresher(stub: FetchStub) -> SnapshotRefresher {
        let config = Config(
            providers: [.claude], menuBar: .claude,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: 60, links: []
        )
        return SnapshotRefresher(
            config: config, snapshotFile: snapshotFile,
            fetch: { _, refresh in stub.next(refresh: refresh) }
        )
    }

    private func answer(claudeFraction: Double, weeklyFraction: Double, checkedAt: Date? = nil) -> PiChainsAnswer {
        let checkedAt = checkedAt ?? start
        return PiChainsAnswer(checkedAt: checkedAt, logins: [
            PiChainsAnswer.Login(
                id: "claude", provider: "claude",
                piLogins: ["anthropic", "claude-bridge"], plan: "max", accountName: nil,
                windows: [
                    PiChainsAnswer.Window(id: "five_hour", usedFraction: claudeFraction, resetsAt: nil, checkedAt: checkedAt),
                    PiChainsAnswer.Window(id: "weekly", usedFraction: weeklyFraction, resetsAt: nil, checkedAt: checkedAt),
                ],
                balance: nil,
                check: PiChainsAnswer.Check(state: "good", checkedAt: checkedAt, reason: nil)),
        ])
    }

    /// The subtitle of the held Claude card in a refresh outcome.
    private func metersSubtitle(_ outcome: SnapshotRefresher.Outcome) -> String? {
        outcome.usageSnapshot.snapshot.sections.compactMap { section -> MetersSection? in
            if case .meters(let meters) = section { return meters }
            return nil
        }.first?.subtitle
    }
}

/// Stands in for the reader at the system's edge: hands out the test's
/// answers in order (the last one again once they run out), counts how
/// often it was asked, and records whether each ask carried a refresh.
private final class FetchStub: @unchecked Sendable {
    private let state: Locked<(results: [Result<PiChainsAnswer, PiChainsReaderError>], refreshFlags: [Bool])>

    init(results: [Result<PiChainsAnswer, PiChainsReaderError>]) {
        state = Locked((results: results, refreshFlags: []))
    }

    var count: Int { state.value.refreshFlags.count }
    var refreshFlags: [Bool] { state.value.refreshFlags }

    func next(refresh: Bool) -> Result<PiChainsAnswer, PiChainsReaderError> {
        state.mutate { state in
            state.refreshFlags.append(refresh)
            return state.results.count > 1 ? state.results.removeFirst() : state.results[0]
        }
    }
}

/// A clock the schedule sleeps against: sleeping advances it by exactly the
/// requested seconds, and past the horizon the sleeper throws
/// CancellationError, ending the run without real waiting.
private final class FakeClock: @unchecked Sendable {
    let start: Date
    let horizon: TimeInterval
    private let slept = Locked<TimeInterval>(0)

    init(start: Date, horizon: TimeInterval) {
        self.start = start
        self.horizon = horizon
    }

    var date: Date { start.addingTimeInterval(slept.value) }

    func sleep(seconds requested: TimeInterval) throws {
        let total = slept.mutate { slept in
            slept += requested
            return slept
        }
        if total > horizon { throw CancellationError() }
    }
}

/// Stands in for the reader at the system's edge and holds each ask's
/// answer until the test releases asks in the order they were asked, so a
/// refresh can overlap a running ask, recording the config and refresh
/// flag each ask was made with. Shared with `SettingsReloadTests`, which
/// needs the configs.
final class GatedFetch: @unchecked Sendable {
    private struct State {
        var continuations: [CheckedContinuation<Result<PiChainsAnswer, PiChainsReaderError>, Never>] = []
        var configs: [Config] = []
        var refreshFlags: [Bool] = []
    }
    private let state = Locked<State>(State())

    var count: Int { state.value.configs.count }
    var configs: [Config] { state.value.configs }
    var refreshFlags: [Bool] { state.value.refreshFlags }

    func fetch(_ config: Config, refresh: Bool) async -> Result<PiChainsAnswer, PiChainsReaderError> {
        await withCheckedContinuation { continuation in
            state.mutate {
                $0.continuations.append(continuation)
                $0.configs.append(config)
                $0.refreshFlags.append(refresh)
            }
        }
    }

    func release(_ result: Result<PiChainsAnswer, PiChainsReaderError>) {
        let continuation = state.mutate { state -> CheckedContinuation<Result<PiChainsAnswer, PiChainsReaderError>, Never>? in
            state.continuations.isEmpty ? nil : state.continuations.removeFirst()
        }
        continuation?.resume(returning: result)
    }
}

/// A lock-guarded value a test closure can append to. Shared with
/// `SettingsReloadTests`, whose stubs record from closures the same way.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&stored)
    }
}
