import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The Gemini provider, at the seams the other providers use: `Gemini.parse`
/// turns one `agy usage --json` output into the Gemini plan's windows, and
/// `Poller.poll` with a stand-in agy program (the system's edge) decides
/// whether the card shows, hides or errors. No test runs the real agy.
final class GeminiTests: XCTestCase {
    // MARK: - Parsing the captured real output

    func testRealFixtureGivesTheWeeklyWindowWithNoPlan() throws {
        let usage = try Gemini.parse(Data(contentsOf: fixture("agy-usage-weekly-only.json")))

        XCTAssertEqual(usage.name, "Gemini")
        XCTAssertNil(usage.plan)
        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
        XCTAssertEqual(usage.windows.map(\.label), ["Weekly"])
        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(
            usage.windows.first?.resetsAt,
            ISO8601DateFormatter().date(from: "2026-12-20T20:50:45Z")
        )
    }

    // MARK: - Parsing hand-made variants

    func testBothWindowsComeFromTheGeminiGroupTheOtherGroupIgnored() throws {
        let usage = try Gemini.parse(Data("""
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Claude and GPT Models","buckets":[
             {"id":"other-five","window":"five_hour","remaining_fraction":0,"reset_time":"2026-12-14T00:00:00Z"},
             {"id":"other-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-21T00:00:00Z"}]},
          {"name":"Gemini Models","buckets":[
             {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.6,"reset_time":"2026-12-20T20:50:45Z"},
             {"id":"gemini-five","window":"five_hour","remaining_fraction":0.25,"reset_time":"2026-12-13T23:50:45Z"}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["five_hour", "weekly"])
        XCTAssertEqual(usage.windows.map(\.label), ["5 Hour", "Weekly"])
        XCTAssertEqual(usage.windows.map(\.usedFraction), [0.75, 0.4])
        XCTAssertEqual(usage.windows.map(\.resetsAt), [
            ISO8601DateFormatter().date(from: "2026-12-13T23:50:45Z"),
            ISO8601DateFormatter().date(from: "2026-12-20T20:50:45Z"),
        ])
    }

    func testFiveHourSpelling5hParsesAsFiveHour() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"5h","remaining_fraction":0.5}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["five_hour"])
        XCTAssertEqual(usage.windows.map(\.label), ["5 Hour"])
        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 0.5, accuracy: 1e-9)
    }

    func testFiveHourSpellingFiveHyphenHourParsesAsFiveHour() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"five-hour","remaining_fraction":0.5}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["five_hour"])
        XCTAssertEqual(usage.windows.map(\.label), ["5 Hour"])
        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 0.5, accuracy: 1e-9)
    }

    func testWeeklyOnlyOutputGivesOneWindow() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"weekly","remaining_fraction":0.5,"reset_time":"2026-12-20T20:50:45Z"}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 0.5, accuracy: 1e-9)
    }

    func testEpochResetGivesNoResetTime() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"weekly","remaining_fraction":0.5,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.count, 1)
        XCTAssertNil(usage.windows.first?.resetsAt)
    }

    func testUnknownBucketIsLeftOutRatherThanShownAsZeroPercent() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"monthly","remaining_fraction":1},
          {"window":"weekly","remaining_fraction":0.5}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
    }

    func testDisabledBucketIsLeftOutRatherThanShownAsZeroPercent() throws {
        let usage = try Gemini.parse(Data("""
        {"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"five_hour","remaining_fraction":1,"disabled":true},
          {"window":"weekly","remaining_fraction":0.5}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 0.5, accuracy: 1e-9)
    }

    func testPlanNameIsShownWhenAgyReportsOneAtTheRoot() throws {
        let usage = try Gemini.parse(Data("""
        {"plan_tier":"Google AI Pro","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[
          {"window":"weekly","remaining_fraction":0.5}]}]}}}
        """.utf8))

        XCTAssertEqual(usage.plan, "Google AI Pro")
    }

    // MARK: - Hiding and failures through the poller, with a stand-in agy

    func testDefaultAgyLocationsAreHomeLocalBinThenHomebrew() {
        XCTAssertEqual(Gemini.liveAgyCandidates.map(\.path), [
            NSHomeDirectory() + "/.local/bin/agy",
            "/opt/homebrew/bin/agy",
        ])
    }

    func testMissingAgyProgramHidesTheGeminiCard() async throws {
        let folder = try temporaryFolder()
        let poll = await pollGemini(agyCandidates: [
            folder.appendingPathComponent("no-such-folder/agy"),
            folder.appendingPathComponent("also-missing/agy"),
        ])

        XCTAssertNil(poll.gemini)
    }

    func testSignedOutAgyHidesTheGeminiCard() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: """
            printf 'Error: not signed in to agy\n' >&2
            exit 1
            """)
        let poll = await pollGemini(agyCandidates: [agy])

        XCTAssertNil(poll.gemini)
    }

    func testApiKeySignInHidesTheGeminiCard() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: """
            printf '%s' '{"status":"ERROR","error":"usage is unavailable when signed in with a Gemini API key"}'
            """)
        let poll = await pollGemini(agyCandidates: [agy])

        XCTAssertNil(poll.gemini)
    }

    func testMissingGeminiGroupHidesTheGeminiCard() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: """
            printf '%s' '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Claude and GPT Models","buckets":[{"window":"weekly","remaining_fraction":0.5}]}]}}}'
            """)
        let poll = await pollGemini(agyCandidates: [agy])

        XCTAssertNil(poll.gemini)
    }

    func testAgyTimeoutShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: "exec sleep 5")
        let poll = await pollGemini(agyCandidates: [agy], timeout: 0.3)

        let failure = try XCTUnwrap(pollFailure(poll), "expected the timeout to show as an error, not a hidden card")
        XCTAssertEqual(failure.localizedDescription, "Gemini usage timed out")
    }

    func testUnreadableAgyOutputShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: "printf 'this is not json'")
        let poll = await pollGemini(agyCandidates: [agy])

        let failure = try XCTUnwrap(pollFailure(poll), "expected unreadable output to show as an error, not a hidden card")
        XCTAssertEqual(failure.localizedDescription, "Could not read the Gemini usage response")
    }

    func testOutputOverOneMiBShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let agy = try standInAgy(in: folder, body: "exec perl -e 'print \"a\" x 2000000'")
        let poll = await pollGemini(agyCandidates: [agy])

        XCTAssertNotNil(pollFailure(poll), "expected output over the cap to show as an error, not a hidden card")
    }

    func testStandInAtTheSecondCandidateAnswersWhenTheFirstIsMissing() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try run.poll.gemini?.get().windows.map(\.id), ["weekly"],
                       "the stand-in at the second candidate answered")
    }

    func testStandInSeesClosedStandardInput() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try recordedText("stdin.txt", in: run.record), "")
    }

    func testStandInSeesAutoUpdateDisabledInTheEnvironment() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try recordedText("env.txt", in: run.record), "true")
    }

    func testStandInSeesTheUsageArguments() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(
            try recordedText("args.txt", in: run.record)
                .split(separator: "\n").map(String.init),
            ["usage", "--json"])
    }

    func testStandInRunsInATemporaryFolder() async throws {
        let run = try await recordedRun()

        let cwd = try recordedWorkingFolder(in: run.record)
        let temporary = FileManager.default.temporaryDirectory.path
        XCTAssertTrue(cwd.hasPrefix(temporary) || cwd.hasPrefix("/private" + temporary),
                      "the working folder \(cwd) is under the temporary folder")
    }

    func testStandInWorkingFolderIsNotTheFolderHoldingTheStandIn() async throws {
        let run = try await recordedRun()

        let cwd = try recordedWorkingFolder(in: run.record)
        XCTAssertNotEqual(cwd, run.folder.path)
    }

    func testStandInWorkingFolderIsPrivate() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(
            try recordedText("mode.txt", in: run.record)
                .trimmingCharacters(in: .whitespacesAndNewlines), "700")
    }

    func testStandInWorkingFolderIsRemovedAfterwards() async throws {
        let run = try await recordedRun()

        let cwd = try recordedWorkingFolder(in: run.record)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cwd),
                       "the working folder \(cwd) is removed afterwards")
    }

    // MARK: - Config and Snapshot

    func testConfigChoosesGeminiForTheLabel() throws {
        let config = try loadConfig(#"{"providers": ["gemini"], "menuBar": "gemini"}"#)

        XCTAssertEqual(config.providers, [.gemini])
        XCTAssertEqual(config.menuBar, .gemini)
    }

    func testSnapshotCarriesAGeminiMetersSectionWithAFiveHourItem() throws {
        let built = geminiSnapshot()

        let meters = try XCTUnwrap(section(built.snapshot, id: "gemini"))
        XCTAssertEqual(meters.title, "Gemini")
        XCTAssertEqual(meters.items.map(\.id), ["five_hour", "weekly"])
    }

    func testSnapshotGeminiPiProvidersIsAntigravity() throws {
        let built = geminiSnapshot()
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try built.encodedData()) as? [String: Any])
        let sections = try XCTUnwrap(root["sections"] as? [[String: Any]])
        let gemini = try XCTUnwrap(sections.first { $0["id"] as? String == "gemini" })

        XCTAssertEqual(gemini["piProviders"] as? [String], ["antigravity"])
    }

    func testGeminiLabelIsFiveHourThenWeekly() {
        XCTAssertEqual(geminiSnapshot().snapshot.label.text, "25% \u{00B7} 40%")
    }

    // MARK: - Helpers

    /// One poll through a recording stand-in agy: the folder holding the
    /// stand-in and its record, the poll, and the folder the stand-in
    /// wrote its record into. The first candidate is missing, so the
    /// stand-in at the second is the one that answers.
    private func recordedRun() async throws -> (folder: URL, record: URL, poll: Poll) {
        let folder = try temporaryFolder()
        let record = folder.appendingPathComponent("record", isDirectory: true)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        let agy = try standInAgy(in: folder, body: """
            printf '%s' "$AGY_CLI_DISABLE_AUTO_UPDATE" > "\(record.path)/env.txt"
            pwd > "\(record.path)/cwd.txt"
            stat -f '%Lp' . > "\(record.path)/mode.txt"
            printf '%s\n' "$@" > "\(record.path)/args.txt"
            stdin=$(cat); printf '%s' "$stdin" > "\(record.path)/stdin.txt"
            cat "\(fixture("agy-usage-weekly-only.json").path)"
            """)
        let poll = await pollGemini(
            agyCandidates: [folder.appendingPathComponent("missing/agy"), agy], timeout: 5)
        return (folder: folder, record: record, poll: poll)
    }

    /// One record file's text, exactly as the recording stand-in wrote it.
    private func recordedText(_ fileName: String, in record: URL) throws -> String {
        try String(contentsOf: record.appendingPathComponent(fileName), encoding: .utf8)
    }

    /// The working folder the recording stand-in ran in, without the
    /// newline `pwd` writes after it.
    private func recordedWorkingFolder(in record: URL) throws -> String {
        try recordedText("cwd.txt", in: record)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Polls only Gemini, with `agyExecutableCandidates` standing in for
    /// where agy may be found and a Keychain read failing the test: the
    /// Gemini card must never come from the Keychain.
    private func pollGemini(agyCandidates: [URL], timeout: TimeInterval = Gemini.usageTimeout) async -> Poll {
        let config = Config(
            providers: [.gemini],
            hidden: Config.Provider.allCases.filter { $0 != .gemini },
            menuBar: .gemini,
            piAuthFile: FileManager.default.temporaryDirectory
                .appendingPathComponent("usage-bar-gemini-auth-\(UUID().uuidString).json"),
            refreshSeconds: 60, links: []
        )
        let credentials = Credentials.live(
            config: config,
            keychain: { service in
                XCTFail("read the Keychain item \(service)")
                return nil
            },
            env: { _ in nil },
            agyExecutableCandidates: agyCandidates,
            agyUsageTimeout: timeout
        )
        return await Poller.poll(config: config, credentials: credentials)
    }

    /// The Gemini poll's error, or nil when it succeeded or was hidden.
    private func pollFailure(_ poll: Poll) -> Error? {
        guard let result = poll.gemini, case .failure(let error) = result else { return nil }
        return error
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-gemini-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A stand-in agy program: an executable shell script at `folder/agy`
    /// whose body is the test's own lines.
    private func standInAgy(in folder: URL, body: String) throws -> URL {
        let script = folder.appendingPathComponent("agy")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// The Snapshot of a Gemini poll with both windows, built at a fixed time.
    private func geminiSnapshot() -> UsageSnapshot {
        let now = ISO8601DateFormatter().date(from: "2026-12-13T18:00:00Z")!
        let usage = SubscriptionUsage(
            name: "Gemini", plan: nil,
            windows: [
                UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.25,
                            resetsAt: now.addingTimeInterval(3 * 3600)),
                UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.40,
                            resetsAt: now.addingTimeInterval(6 * 86400)),
            ]
        )
        let config = Config(
            providers: [.gemini], menuBar: .gemini,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: 60, links: []
        )
        return SnapshotBuilder.build(
            config: config, poll: Poll(gemini: .success(usage)), now: now)
    }

    private func section(_ snapshot: Snapshot, id: String) -> MetersSection? {
        snapshot.sections.compactMap { candidate -> MetersSection? in
            guard case .meters(let meters) = candidate, meters.id == id else { return nil }
            return meters
        }.first
    }
}
