import XCTest
import Foundation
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

    func testAnswerWithoutTheReaderIsMissingReader() async throws {
        let folder = try temporaryFolder()

        let result = await PiChainsReader().answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .missingReader)
    }

    func testAnswerWithNoNodeAtAnyInjectedCandidateIsMissingNode() async throws {
        let folder = try temporaryFolder()
        try installStandInReader(in: folder, answerFile: fixture("pi-chains-usage.json"))

        let result = await PiChainsReader(nodeCandidates: [])
            .answer(config: config(in: folder), refresh: false)

        XCTAssertEqual(result.failure, .missingNode)
    }

    // MARK: - Helpers

    private func config(in folder: URL) -> Config {
        Config(
            providers: Config.Provider.allCases, menuBar: .claude,
            piAuthFile: folder.appendingPathComponent("auth.json"),
            refreshSeconds: 60, links: []
        )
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
        let reader = folder
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains/bin/pi-chains-usage.mjs")
        try FileManager.default.createDirectory(
            at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        let record = argsLog.map { "writeFileSync(\(quoted($0.path)), JSON.stringify(process.argv.slice(2)));\n" } ?? ""
        let script = """
        import { readFileSync\(argsLog == nil ? "" : ", writeFileSync") } from "node:fs";
        \(record)process.stdout.write(readFileSync(\(quoted(answerFile.path)), "utf8"));
        """
        try Data(script.utf8).write(to: reader)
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
