import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The Muse Code provider, at the seams the other providers use:
/// `MuseCode.parse` turns one `muse usage --json` output into the plan's
/// windows, and `Poller.poll` with a stand-in muse program (the system's
/// edge) decides whether the card shows, hides or errors. No test runs
/// the real muse.
final class MuseCodeTests: XCTestCase {
    // MARK: - Parsing the captured real output

    func testCapturedFixtureGivesEverydayUsageWithFiveHourAndWeeklyWindows() throws {
        let usage = try MuseCode.parse(Data(contentsOf: fixture("muse-usage.json")))

        XCTAssertEqual(usage.name, "Muse Code")
        XCTAssertEqual(usage.plan, "Everyday Usage")
        XCTAssertEqual(usage.windows.map(\.id), ["five_hour", "weekly"])
        XCTAssertEqual(usage.windows.map(\.label), ["5 Hour", "Weekly"])
        XCTAssertEqual(usage.windows.map(\.usedFraction), [0.10, 0.13])
        XCTAssertEqual(usage.windows.map(\.resetsAt), [
            Date(timeIntervalSince1970: 1_797_874_674),
            Date(timeIntervalSince1970: 1_798_416_000),
        ])
    }

    // MARK: - Parsing hand-made variants

    func testMissingFiveHourWindowIsLeftOut() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Everyday Usage","weekly":{"usedPercent":13,"resetsAtMs":1798416000000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
    }

    func testWindowWithoutUsedPercentIsLeftOut() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Everyday Usage","window":{"resetsAtMs":1797874674000},"weekly":{"usedPercent":13,"resetsAtMs":1798416000000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
    }

    func testZeroResetTimeGivesNoResetTime() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Everyday Usage","window":{"usedPercent":10,"resetsAtMs":0},"weekly":{"usedPercent":13,"resetsAtMs":1798416000000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.windows.count, 2)
        XCTAssertNil(usage.windows.first?.resetsAt)
    }

    func testMissingResetTimeGivesNoResetTime() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Everyday Usage","window":{"usedPercent":10},"weekly":{"usedPercent":13,"resetsAtMs":1798416000000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.windows.count, 2)
        XCTAssertNil(usage.windows.first?.resetsAt)
    }

    func testAnotherPlanTierShowsOnlyThePartAfterMuseCode() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Power Usage","window":{"usedPercent":10,"resetsAtMs":1797874674000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.plan, "Power Usage")
    }

    func testEmptyTierGivesNoPlanName() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"","window":{"usedPercent":10,"resetsAtMs":1797874674000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertNil(usage.plan)
    }

    func testUsedPercentOverOneHundredIsKeptAtOne() throws {
        let usage = try MuseCode.parse(Data("""
        {"schemaVersion":1,"allowance":{"tier":"Muse Code Everyday Usage","window":{"usedPercent":150,"resetsAtMs":1797874674000}},"reason":null,"hint":null}
        """.utf8))

        XCTAssertEqual(usage.windows.first?.usedFraction ?? -1, 1, accuracy: 1e-9)
    }

    // MARK: - Hiding and failures through the poller, with a stand-in muse

    func testDefaultMuseLocationsAreHomeLocalBinThenHomebrew() {
        XCTAssertEqual(MuseCode.liveMuseCandidates.map(\.path), [
            NSHomeDirectory() + "/.local/bin/muse",
            "/opt/homebrew/bin/muse",
        ])
    }

    func testMissingMuseProgramHidesTheMuseCodeCard() async throws {
        let folder = try temporaryFolder()
        let poll = await pollMuse(museCandidates: [
            folder.appendingPathComponent("no-such-folder/muse"),
            folder.appendingPathComponent("also-missing/muse"),
        ])

        XCTAssertNil(poll.museCode)
    }

    func testSignedOutMuseHidesTheMuseCodeCard() async throws {
        let folder = try temporaryFolder()
        let muse = try standInMuse(in: folder, body: """
            printf 'muse usage: not logged in: run muse login first\n' >&2
            exit 1
            """)
        let poll = await pollMuse(museCandidates: [muse])

        XCTAssertNil(poll.museCode)
    }

    func testNullAllowanceHidesTheMuseCodeCard() async throws {
        let folder = try temporaryFolder()
        let muse = try standInMuse(in: folder, body: """
            printf '%s' '{"schemaVersion":1,"allowance":null,"reason":null,"hint":null}'
            """)
        let poll = await pollMuse(museCandidates: [muse])

        XCTAssertNil(poll.museCode)
    }

    func testMuseTimeoutShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let muse = try standInMuse(in: folder, body: "exec sleep 5")
        let poll = await pollMuse(museCandidates: [muse], timeout: 0.3)

        let failure = try XCTUnwrap(pollFailure(poll), "expected the timeout to show as an error, not a hidden card")
        XCTAssertEqual(failure.localizedDescription, "Muse Code usage timed out")
    }

    func testUnreadableMuseOutputShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let muse = try standInMuse(in: folder, body: "printf 'this is not json'")
        let poll = await pollMuse(museCandidates: [muse])

        let failure = try XCTUnwrap(pollFailure(poll), "expected unreadable output to show as an error, not a hidden card")
        XCTAssertEqual(failure.localizedDescription, "Could not read the Muse Code usage response")
    }

    func testOutputOverTheCapShowsAPlainError() async throws {
        let folder = try temporaryFolder()
        let muse = try standInMuse(in: folder, body: "exec perl -e 'print \"a\" x 2000000'")
        let poll = await pollMuse(museCandidates: [muse])

        let failure = try XCTUnwrap(pollFailure(poll), "expected output over the cap to show as an error, not a hidden card")
        XCTAssertEqual(failure.localizedDescription, "Could not read the Muse Code usage response")
    }

    func testStandInAtTheSecondCandidateAnswersWhenTheFirstIsMissing() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try run.poll.museCode?.get().windows.map(\.id), ["five_hour", "weekly"],
                       "the stand-in at the second candidate answered")
    }

    func testStandInSeesClosedStandardInput() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try recordedText("stdin.txt", in: run.record), "")
    }

    func testStandInSeesNoAutoUpdateInTheEnvironment() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try recordedText("no-auto-update.txt", in: run.record), "1")
    }

    func testStandInSeesLoginDisabledInTheEnvironment() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(try recordedText("login.txt", in: run.record), "0")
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

    func testConfigChoosesMuseCodeForTheLabel() throws {
        let config = try loadConfig(#"{"providers": ["muse"], "menuBar": "muse"}"#)

        XCTAssertEqual(config.providers, [.museCode])
        XCTAssertEqual(config.menuBar, .museCode)
    }

    func testSnapshotCarriesAMuseMetersSectionWithFiveHourAndWeeklyItems() throws {
        let built = museSnapshot()

        let meters = try XCTUnwrap(section(built.snapshot, id: "muse"))
        XCTAssertEqual(meters.title, "Muse Code")
        XCTAssertEqual(meters.subtitle, "Everyday Usage")
        XCTAssertEqual(meters.items.map(\.id), ["five_hour", "weekly"])
    }

    func testSnapshotMusePiProvidersIsMuseSdk() throws {
        let built = museSnapshot()
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try built.encodedData()) as? [String: Any])
        let sections = try XCTUnwrap(root["sections"] as? [[String: Any]])
        let muse = try XCTUnwrap(sections.first { $0["id"] as? String == "muse" })

        XCTAssertEqual(muse["piProviders"] as? [String], ["muse-sdk"])
    }

    func testMuseCodeLabelIsFiveHourThenWeekly() {
        XCTAssertEqual(museSnapshot().snapshot.label.text, "25% \u{00B7} 40%")
    }

    // MARK: - Helpers

    /// One poll through a recording stand-in muse: the folder holding the
    /// stand-in and its record, the poll, and the folder the stand-in
    /// wrote its record into. The first candidate is missing, so the
    /// stand-in at the second is the one that answers.
    private func recordedRun() async throws -> (folder: URL, record: URL, poll: Poll) {
        let folder = try temporaryFolder()
        let record = folder.appendingPathComponent("record", isDirectory: true)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        let muse = try standInMuse(in: folder, body: """
            printf '%s' "$MUSE_NO_AUTO_UPDATE" > "\(record.path)/no-auto-update.txt"
            printf '%s' "$MUSE_LOGIN" > "\(record.path)/login.txt"
            pwd > "\(record.path)/cwd.txt"
            stat -f '%Lp' . > "\(record.path)/mode.txt"
            printf '%s\n' "$@" > "\(record.path)/args.txt"
            stdin=$(cat); printf '%s' "$stdin" > "\(record.path)/stdin.txt"
            cat "\(fixture("muse-usage.json").path)"
            """)
        let poll = await pollMuse(
            museCandidates: [folder.appendingPathComponent("missing/muse"), muse], timeout: 5)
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

    /// Polls only Muse Code, with `museExecutableCandidates` standing in
    /// for where muse may be found and a Keychain read failing the test:
    /// the Muse Code card must never come from the Keychain.
    private func pollMuse(museCandidates: [URL], timeout: TimeInterval = MuseCode.usageTimeout) async -> Poll {
        let config = Config(
            providers: [.museCode],
            hidden: Config.Provider.allCases.filter { $0 != .museCode },
            menuBar: .museCode,
            piAuthFile: FileManager.default.temporaryDirectory
                .appendingPathComponent("usage-bar-muse-auth-\(UUID().uuidString).json"),
            refreshSeconds: 60, links: []
        )
        let credentials = Credentials.live(
            config: config,
            keychain: { service in
                XCTFail("read the Keychain item \(service)")
                return nil
            },
            env: { _ in nil },
            agyExecutableCandidates: [],
            museExecutableCandidates: museCandidates,
            museUsageTimeout: timeout
        )
        return await Poller.poll(config: config, credentials: credentials)
    }

    /// The Muse Code poll's error, or nil when it succeeded or was hidden.
    private func pollFailure(_ poll: Poll) -> Error? {
        guard let result = poll.museCode, case .failure(let error) = result else { return nil }
        return error
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-muse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A stand-in muse program: an executable shell script at `folder/muse`
    /// whose body is the test's own lines.
    private func standInMuse(in folder: URL, body: String) throws -> URL {
        let script = folder.appendingPathComponent("muse")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// The Snapshot of a Muse Code poll with both windows, built at a fixed time.
    private func museSnapshot() -> UsageSnapshot {
        let now = ISO8601DateFormatter().date(from: "2026-12-13T18:00:00Z")!
        let usage = SubscriptionUsage(
            name: "Muse Code", plan: "Everyday Usage",
            windows: [
                UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.25,
                            resetsAt: now.addingTimeInterval(3 * 3600)),
                UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.40,
                            resetsAt: now.addingTimeInterval(6 * 86400)),
            ]
        )
        let config = Config(
            providers: [.museCode], menuBar: .museCode,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: 60, links: []
        )
        return SnapshotBuilder.build(
            config: config, poll: Poll(museCode: .success(usage)), now: now)
    }

    private func section(_ snapshot: Snapshot, id: String) -> MetersSection? {
        snapshot.sections.compactMap { candidate -> MetersSection? in
            guard case .meters(let meters) = candidate, meters.id == id else { return nil }
            return meters
        }.first
    }
}
