import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The reader seam itself: one ask of the stand-in reader in a temporary
/// pi folder, through injected Node candidates, decoded or refused for
/// the one plain reason it could not be had. What the reader prints is
/// never part of a refusal.
final class PiChainsReaderTests: XCTestCase {
    func testAnswerDecodesTheCommittedReaderAnswerThroughInjectedNodeCandidates() async throws {
        let folder = try temporaryFolder()
        try installStandInReader(in: folder, answerFile: fixture("pi-chains-usage.json"))
        let missing = URL(fileURLWithPath: "/nonexistent/node")
        let reader = PiChainsReader(nodeCandidates: [missing] + PiChainsReader.liveNodeCandidates)

        let result = await reader.answer(config: config(in: folder), refresh: false)

        let answer = try XCTUnwrap(result.success)
        XCTAssertEqual(answer.logins.count, 9)
        let claude = try XCTUnwrap(answer.logins.first { $0.id == "claude" })
        XCTAssertEqual(claude.plan, "max")
        XCTAssertEqual(claude.windows.first?.usedFraction, 0.12)
        let seat = try XCTUnwrap(answer.logins.first { $0.id == "codex:openai-codex" })
        XCTAssertEqual(seat.resetCredits.count, 2)
        XCTAssertEqual(seat.resetCredits.first?.title, "Full reset (Weekly + 5 hr)")
        XCTAssertEqual(seat.note, "Your workspace is out of credits. Add credits to continue using Codex.")
        let harbor = try XCTUnwrap(answer.logins.first { $0.provider == "tokenharbor" })
        XCTAssertEqual(harbor.balance, nil)
        XCTAssertEqual(harbor.windows.first?.id, "weekly")
    }

    func testRefreshAskPassesRefreshAndAScheduledAskDoesNot() async throws {
        let folder = try temporaryFolder()
        let argsLog = folder.appendingPathComponent("reader-args.json")
        try installStandInReader(in: folder, answerFile: fixture("pi-chains-usage.json"), argsLog: argsLog)
        let reader = PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)

        _ = await reader.answer(config: config(in: folder), refresh: false)
        let scheduled = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: argsLog)) as? [String])
        XCTAssertEqual(scheduled, ["--json", "--agent-dir", folder.path])

        _ = await reader.answer(config: config(in: folder), refresh: true)
        let refreshed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: argsLog)) as? [String])
        XCTAssertEqual(refreshed, ["--json", "--agent-dir", folder.path, "--refresh"])
    }

    func testAnswerWithNoPiChainsFolderIsMissingPiChains() async throws {
        let folder = try temporaryFolder()

        let result = await PiChainsReader().answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .missingPiChains)
    }

    func testAnswerWithNoNodeAtAnyInjectedCandidateIsMissingNodeAndTheNoticeSaysNodeIsMissing() async throws {
        let folder = try temporaryFolder()
        try installStandInReader(in: folder, answerFile: fixture("pi-chains-usage.json"))
        let candidates = [
            URL(fileURLWithPath: "/nonexistent-node-a/node"),
            URL(fileURLWithPath: "/nonexistent-node-b/node"),
        ]

        let result = await PiChainsReader(nodeCandidates: candidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .missingNode)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "Node is missing, so pi-chains cannot be run")
    }

    func testAnswerWithAPiChainsFolderThatLacksTheReaderIsNeedsUpdatingAndTheNoticeSaysPiChainsNeedsUpdating() async throws {
        let folder = try temporaryFolder()
        let piChainsFolder = folder
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains")
        try FileManager.default.createDirectory(
            at: piChainsFolder, withIntermediateDirectories: true)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .needsUpdating)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "pi-chains needs updating, so usage-bar cannot use its usage reader. Run pi update git:github.com/bradley-mankoff/pi-chains")
    }

    func testAReaderThatRefusesExceptIsNeedsUpdatingAndTheNoticeSaysPiChainsNeedsUpdating() async throws {
        let folder = try temporaryFolder()
        let script = """
        import { readFileSync } from "node:fs";
        if (process.argv.includes("--except")) {
          process.stderr.write("unknown option --except");
          process.exit(2);
        }
        process.stdout.write(readFileSync(\(quoted(fixture("pi-chains-usage.json").path)), "utf8"));
        """
        try installReaderScript(in: folder, script: script)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder, hidden: [.gemini]), refresh: false)

        XCTAssertEqual(result.failure, .needsUpdating)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "pi-chains needs updating, so usage-bar cannot use its usage reader. Run pi update git:github.com/bradley-mankoff/pi-chains")
    }

    func testAReaderThatFailsForAnotherReasonWhileAProviderIsHiddenDoesNotSayPiChainsNeedsUpdating() async throws {
        let folder = try temporaryFolder()
        let script = """
        process.stderr.write("could not read the login file");
        process.exit(1);
        """
        try installReaderScript(in: folder, script: script)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder, hidden: [.gemini]), refresh: false)

        XCTAssertEqual(result.failure, .couldNotRun)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "usage-bar could not get its numbers from pi-chains")
    }

    func testAReaderThatRunsPastAShortLimitIsTimedOutAndTheNoticeSaysItTookTooLong() async throws {
        let folder = try temporaryFolder()
        let script = """
        await new Promise((resolve) => setTimeout(resolve, 5000));
        process.stdout.write("{}");
        """
        try installReaderScript(in: folder, script: script)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates, timeout: 0.5)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .timedOut)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "pi-chains took too long to answer")
    }

    func testAReaderThatPrintsSomethingOtherThanTheExpectedDocumentIsABadAnswerAndTheNoticeSaysItCouldNotBeRead() async throws {
        let folder = try temporaryFolder()
        try installReaderScript(in: folder, script: "process.stdout.write(\"not the expected document\");")

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .badAnswer)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "The answer from pi-chains could not be read")
    }

    func testNoNoticeShowsAnythingTheReaderPrintedOnEitherOutput() async throws {
        let folder = try temporaryFolder()
        let marker = "MARKED-READER-OUTPUT-9f3b"
        let script = """
        process.stdout.write(\(quoted(marker)));
        process.stderr.write(\(quoted(marker)));
        process.exit(1);
        """
        try installReaderScript(in: folder, script: script)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .couldNotRun)
        let error = try XCTUnwrap(result.failure)
        let built = SnapshotBuilder.build(
            config: config(in: folder), answer: nil, readerError: error,
            now: Date(timeIntervalSince1970: 1_700_000_000))
        let encoded = String(decoding: try built.encodedData(), as: UTF8.self)
        XCTAssertFalse(encoded.contains(marker), "the Snapshot must never show what the reader printed")
    }

    func testNoNoticeShowsAnythingTheReaderPrintedWhenItsAnswerCannotBeRead() async throws {
        let folder = try temporaryFolder()
        let marker = "MARKED-READER-OUTPUT-9f3b"
        let script = """
        process.stdout.write(\(quoted(marker)));
        process.stderr.write(\(quoted(marker)));
        """
        try installReaderScript(in: folder, script: script)

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .badAnswer)
        let error = try XCTUnwrap(result.failure)
        let built = SnapshotBuilder.build(
            config: config(in: folder), answer: nil, readerError: error,
            now: Date(timeIntervalSince1970: 1_700_000_000))
        let encoded = String(decoding: try built.encodedData(), as: UTF8.self)
        XCTAssertFalse(encoded.contains(marker), "the Snapshot must never show what the reader printed")
    }

    // MARK: - The bounded run: no input, a private temporary folder, an output cap

    func testStandInReaderRunsInATemporaryFolder() async throws {
        let run = try await recordedRun()

        let temporary = FileManager.default.temporaryDirectory.path
        XCTAssertTrue(run.cwd.hasPrefix(temporary) || run.cwd.hasPrefix("/private" + temporary),
                      "the working folder \(run.cwd) is under the temporary folder")
    }

    func testStandInReaderWorkingFolderIsNotThePiFolder() async throws {
        let run = try await recordedRun()

        XCTAssertNotEqual(
            URL(fileURLWithPath: run.cwd).resolvingSymlinksInPath().path,
            run.folder.resolvingSymlinksInPath().path)
    }

    func testStandInReaderWorkingFolderIsPrivate() async throws {
        let run = try await recordedRun()

        XCTAssertEqual(run.record["mode"], "700")
    }

    func testStandInReaderWorkingFolderIsRemovedAfterwards() async throws {
        let run = try await recordedRun()

        XCTAssertFalse(FileManager.default.fileExists(atPath: run.cwd),
                       "the working folder \(run.cwd) is removed afterwards")
    }

    func testAReaderThatPrintsMoreOutputThanTheCapCouldNotRun() async throws {
        let folder = try temporaryFolder()
        try installReaderScript(in: folder, script: "process.stdout.write(\"a\".repeat(2000000));")

        let result = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates)
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .couldNotRun)
        let error = try XCTUnwrap(result.failure)
        let notice = try notice(for: error, in: folder)
        XCTAssertEqual(notice.text, "usage-bar could not get its numbers from pi-chains")
    }

    // MARK: - Helpers

    private func config(in folder: URL, hidden: [Config.Provider] = []) -> Config {
        Config(
            providers: Config.Provider.allCases, hidden: hidden, menuBar: .claude,
            piAuthFile: folder.appendingPathComponent("auth.json"),
            refreshSeconds: 60, links: []
        )
    }

    /// The first notice section the builder draws for `error` in
    /// `folder`'s config: the notice a person would see for that ask.
    private func notice(for error: PiChainsReaderError, in folder: URL) throws -> NoticeSection {
        let built = SnapshotBuilder.build(
            config: config(in: folder), answer: nil, readerError: error,
            now: Date(timeIntervalSince1970: 1_700_000_000))
        return try XCTUnwrap(
            built.snapshot.sections.compactMap { section -> NoticeSection? in
                if case .notice(let notice) = section { return notice }
                return nil
            }.first,
            "expected a pi-chains notice")
    }

    /// Writes `script` as the stand-in reader at the one place it is
    /// looked for, inside the pi folder `folder`.
    private func installReaderScript(in folder: URL, script: String) throws {
        let reader = folder
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains/bin/pi-chains-usage.mjs")
        try FileManager.default.createDirectory(
            at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: reader)
    }

    /// One ask through a recording stand-in reader: it records its
    /// working folder and that folder's permissions as JSON, then prints the
    /// committed reader answer.
    private func recordedRun() async throws -> (folder: URL, record: [String: String], cwd: String) {
        let folder = try temporaryFolder()
        let record = folder.appendingPathComponent("reader-record.json")
        let script = """
        import { readFileSync, writeFileSync, statSync } from "node:fs";
        writeFileSync(\(quoted(record.path)), JSON.stringify({
          cwd: process.cwd(),
          mode: (statSync(process.cwd()).mode & 0o777).toString(8),
        }));
        process.stdout.write(readFileSync(\(quoted(fixture("pi-chains-usage.json").path)), "utf8"));
        """
        try installReaderScript(in: folder, script: script)

        _ = await PiChainsReader(nodeCandidates: PiChainsReader.liveNodeCandidates, timeout: 5)
            .answer(config: config(in: folder), refresh: false)
        let recorded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: String],
            "the stand-in reader recorded its run")
        return (folder, recorded, try XCTUnwrap(recorded["cwd"]))
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A stand-in reader at the one place it is looked for, printing the
    /// answer file's bytes as the reader does, and recording its
    /// arguments at `argsLog` when one is given.
    private func installStandInReader(in folder: URL, answerFile: URL, argsLog: URL? = nil) throws {
        let record = argsLog.map { "writeFileSync(\(quoted($0.path)), JSON.stringify(process.argv.slice(2)));\n" } ?? ""
        let script = """
        import { readFileSync\(argsLog == nil ? "" : ", writeFileSync") } from "node:fs";
        \(record)process.stdout.write(readFileSync(\(quoted(answerFile.path)), "utf8"));
        """
        try installReaderScript(in: folder, script: script)
    }

    private func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

private extension Result {
    var success: Success? {
        if case .success(let value) = self { return value }
        return nil
    }

    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
