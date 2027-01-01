import XCTest
import Foundation
import BarSnapshot
import UsageCore

/// The built `usage-bar-snapshot` program, run as the status page runs it:
/// one fresh reader answer printed as one Bar Snapshot, nothing secret.
/// The stand-in reader is a small program written into a temporary pi
/// folder at the one place the reader is found, recording its arguments
/// and printing a committed (or test-written) answer, exactly as the
/// installed reader does.
final class SnapshotProgramTests: XCTestCase {
    /// The test target depends on the program target, so SwiftPM builds the
    /// program beside this test bundle under `.build/debug`.
    private var builtProgram: URL {
        repoRoot.appendingPathComponent(".build/debug/usage-bar-snapshot")
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UsageCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testBuiltProgramWithEveryProviderHiddenPrintsAValidSnapshotWithNoAccountSections() throws {
        let folder = try temporaryFolder()
        let argsLog = folder.appendingPathComponent("reader-args.json")
        try installStandInReader(in: folder, answerFile: try writeAnswer(emptyAnswer, in: folder), argsLog: argsLog)
        let everyProvider = Config.Provider.allCases
            .map { "\"\($0.rawValue)\"" }
            .joined(separator: ", ")
        let configFile = try writeConfig(in: folder, hidden: everyProvider)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        let snapshot = try Snapshot.decode(output)
        XCTAssertEqual(snapshot.schema, "bar-snapshot/1")
        XCTAssertEqual(snapshot.source, "usage-bar")
        XCTAssertEqual(snapshot.title, "Usage")
        XCTAssertTrue(snapshot.sections.isEmpty)
        XCTAssertEqual(snapshot.label.text, "?")
    }

    // MARK: - The committed reader answer, field by field

    /// The expected Snapshot was made by running the builder as it stood
    /// before this change, on a poll holding the same numbers as the
    /// committed reader answer, at the answer's own time. The program's
    /// Snapshot must match it in every field the menu shows: section ids,
    /// titles, subtitles, item ids, names, value texts, colours, reset
    /// times, the label and each section's piProviders. Three things cannot
    /// match a committed file: `generatedAt`, which is the run's own
    /// time; a figures item's countdown text and orange-within-two-
    /// days colour, which both count down to its expiry from the run's
    /// time; and a meters subtitle's age ("8m old"), which counts from
    /// the fixture's own checkedAt times to the run's time. A figures
    /// item's name and `until` time, and a subtitle's words before its
    /// age, still compare, and the orange reset and the age itself are
    /// judged at the builder seam with a fixed clock.
    func testBuiltProgramWithCommittedReaderAnswerPrintsTheExpectedSnapshotFieldByField() throws {
        let folder = try temporaryFolder()
        try installStandInReader(in: folder, answerFile: fixture("pi-chains-usage.json"), argsLog: folder.appendingPathComponent("reader-args.json"))
        let configFile = try writeConfig(in: folder, hidden: nil)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        try assertMatchesExpected(output, expected: Data(contentsOf: fixture("expected-snapshot.json")))
    }

    func testBuiltProgramWithNoPiChainsPrintsTheMissingNoticeFirstWithTheInstallCommandAndTheLinkCards() throws {
        let folder = try temporaryFolder()
        let configFile = try writeConfig(
            in: folder, hidden: nil,
            links: #"[{"title": "OpenAI usage", "url": "https://example.com/usage"}]"#)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        let snapshot = try Snapshot.decode(output)
        XCTAssertEqual(snapshot.label.text, "?")
        guard case .notice(let notice) = snapshot.sections.first else {
            return XCTFail("expected a pi-chains notice first, got \(snapshot.sections.first?.kind.rawValue ?? "none")")
        }
        XCTAssertEqual(notice.id, "pi-chains")
        XCTAssertEqual(notice.title, "pi-chains is missing")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "pi install git:github.com/bradley-mankoff/pi-chains")
        guard case .links(let links) = snapshot.sections.last else {
            return XCTFail("expected the configured link cards last, got \(snapshot.sections.last?.kind.rawValue ?? "none")")
        }
        XCTAssertEqual(links.items.map(\.title), ["OpenAI usage"])
        XCTAssertEqual(links.items.map(\.url), [URL(string: "https://example.com/usage")!])
    }

    /// The same committed answer without a seat's `resetCredits` and
    /// `note` — as an installed reader that has not gained them yet
    /// answers — gives the same cards without the figures or the note.
    func testBuiltProgramWithNoResetCreditsOrNoteShowsTheSameCardsWithoutThem() throws {
        let folder = try temporaryFolder()
        var root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture("pi-chains-usage.json"))) as? [String: Any])
        var logins = try XCTUnwrap(root["logins"] as? [[String: Any]])
        for index in logins.indices where logins[index]["provider"] as? String == "codex" {
            logins[index]["resetCredits"] = nil
            logins[index]["note"] = nil
        }
        root["logins"] = logins
        let answerFile = folder.appendingPathComponent("answer.json")
        try JSONSerialization.data(withJSONObject: root).write(to: answerFile)
        try installStandInReader(in: folder, answerFile: answerFile, argsLog: folder.appendingPathComponent("reader-args.json"))
        let configFile = try writeConfig(in: folder, hidden: nil)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        var expected = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture("expected-snapshot.json"))) as? [String: Any])
        let sections = try XCTUnwrap(expected["sections"] as? [[String: Any]])
        expected["sections"] = sections.filter {
            $0["kind"] as? String != "figures" && $0["id"] as? String != "codex:openai-codex-note"
        }
        try assertMatchesExpected(output, expected: try JSONSerialization.data(withJSONObject: expected))

        let snapshot = try Snapshot.decode(output)
        XCTAssertFalse(snapshot.sections.contains { $0.kind == .figures })
    }

    // MARK: - How the reader is asked

    func testReaderIsRunWithJSONAndAgentDirAndOneExceptForEachHiddenProviderAndNoLoginName() throws {
        let folder = try temporaryFolder()
        let argsLog = folder.appendingPathComponent("reader-args.json")
        try installStandInReader(in: folder, answerFile: try writeAnswer(emptyAnswer, in: folder), argsLog: argsLog)
        let configFile = try writeConfig(in: folder, hidden: "\"gemini\", \"muse\"")

        _ = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        let arguments = try recordedArguments(argsLog)
        XCTAssertEqual(arguments, ["--json", "--agent-dir", folder.path, "--except", "gemini", "--except", "muse"])
    }

    func testReaderIsRunWithNoExceptWhenNothingIsHidden() throws {
        let folder = try temporaryFolder()
        let argsLog = folder.appendingPathComponent("reader-args.json")
        try installStandInReader(in: folder, answerFile: try writeAnswer(emptyAnswer, in: folder), argsLog: argsLog)
        let configFile = try writeConfig(in: folder, hidden: nil)

        _ = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])

        let arguments = try recordedArguments(argsLog)
        XCTAssertEqual(arguments, ["--json", "--agent-dir", folder.path])
        XCTAssertFalse(arguments.contains("--refresh"))
    }

    // MARK: - What each login's state draws

    func testSignedOutHasNoCardFailedWithNoNumbersIsRedWithTheReasonWindowlessMuseHasNoCardUnknownProviderIsSkippedAndFailedWithKeptNumbersShows() throws {
        let folder = try temporaryFolder()
        let answer = """
        {"schema": "pi-chains-usage/1", "checkedAt": "2026-12-13T17:59:30.000Z", "logins": [
          {"id": "claude", "provider": "claude", "piLogins": ["anthropic", "claude-bridge"], "plan": "max",
           "accountName": null, "windows": [], "balance": null,
           "check": {"state": "signed-out", "checkedAt": "2026-12-13T17:59:00.000Z", "reason": "no unexpired token"}},
          {"id": "opencode-go", "provider": "opencode-go", "piLogins": ["opencode-go"], "plan": null,
           "accountName": null,
           "windows": [{"id": "five_hour", "percentUsed": 4, "resetsAt": "2026-12-13T19:30:00.000Z", "checkedAt": "2026-12-13T17:59:00.000Z"}],
           "balance": null, "check": {"state": "good", "checkedAt": "2026-12-13T17:59:00.000Z"}},
          {"id": "gemini", "provider": "gemini", "piLogins": ["antigravity"], "plan": null,
           "accountName": null, "windows": [], "balance": null,
           "check": {"state": "failed", "checkedAt": "2026-12-13T17:59:00.000Z", "reason": "the Gemini check could not be reached"}},
          {"id": "muse", "provider": "muse", "piLogins": ["muse-sdk"], "plan": "Everyday Usage",
           "accountName": null, "windows": [], "balance": null,
           "check": {"state": "good", "checkedAt": "2026-12-13T17:59:00.000Z"}},
          {"id": "xai", "provider": "xai", "piLogins": ["xai"], "plan": null,
           "accountName": null,
           "windows": [{"id": "five_hour", "percentUsed": 10, "resetsAt": null, "checkedAt": "2026-12-13T17:59:00.000Z"}],
           "balance": null, "check": {"state": "good", "checkedAt": "2026-12-13T17:59:00.000Z"}},
          {"id": "tokenharbor:tokenharbor", "provider": "tokenharbor", "piLogins": ["tokenharbor"], "plan": "Agent Pass",
           "accountName": null,
           "windows": [{"id": "weekly", "percentUsed": 16, "resetsAt": "2026-12-19T18:00:00.000Z", "checkedAt": "2026-12-13T17:59:00.000Z"}],
           "balance": null,
           "check": {"state": "failed", "checkedAt": "2026-12-13T17:59:00.000Z", "reason": "Token Harbor usage timed out"}}
        ]}
        """
        try installStandInReader(in: folder, answerFile: try writeAnswer(answer, in: folder), argsLog: folder.appendingPathComponent("reader-args.json"))
        let configFile = try writeConfig(in: folder, hidden: nil)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])
        let snapshot = try Snapshot.decode(output)

        XCTAssertEqual(snapshot.sections.map { $0.id ?? "" }, ["opencode-go", "gemini", "tokenharbor"])
        let notices = snapshot.sections.compactMap { section -> NoticeSection? in
            if case .notice(let notice) = section { return notice }
            return nil
        }
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.title, "Gemini")
        XCTAssertEqual(notices.first?.color, .red)
        XCTAssertEqual(notices.first?.text, "the Gemini check could not be reached")
        let meters = snapshot.sections.compactMap { section -> MetersSection? in
            if case .meters(let meters) = section { return meters }
            return nil
        }
        let harbor = try XCTUnwrap(meters.first { $0.id == "tokenharbor" })
        XCTAssertEqual(harbor.items.first?.value.text, "16% used",
                       "a failed check with kept numbers still shows them")
        XCTAssertEqual(snapshot.label.text, "?")
    }

    /// Muse Code's no-card exception is for a good check with no
    /// allowance (which reaches the bar as a good check with no
    /// windows here, and as signed-out from a null allowance). A
    /// failed check with no kept numbers is a failure like any other
    /// login's: a red notice with the reader's reason.
    func testFailedMuseCodeWithNoNumbersIsARedNoticeWithTheReadersReason() throws {
        let folder = try temporaryFolder()
        let answer = """
        {"schema": "pi-chains-usage/1", "checkedAt": "2026-12-13T17:59:30.000Z", "logins": [
          {"id": "muse", "provider": "muse", "piLogins": ["muse-sdk"], "plan": null,
           "accountName": null, "windows": [], "balance": null,
           "check": {"state": "failed", "checkedAt": "2026-12-13T17:59:00.000Z", "reason": "muse did not answer in time"}}
        ]}
        """
        try installStandInReader(in: folder, answerFile: try writeAnswer(answer, in: folder), argsLog: folder.appendingPathComponent("reader-args.json"))
        let configFile = try writeConfig(in: folder, hidden: nil)

        let output = try run(executable: builtProgram, arguments: [configFile.path], environment: [:])
        let snapshot = try Snapshot.decode(output)

        guard case .notice(let notice) = snapshot.sections.first else {
            return XCTFail("expected a Muse Code notice first, got \(snapshot.sections.first?.kind.rawValue ?? "none")")
        }
        XCTAssertEqual(notice.id, "muse")
        XCTAssertEqual(notice.title, "Muse Code")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "muse did not answer in time")
        XCTAssertEqual(snapshot.sections.count, 1)
    }

    // MARK: - Helpers

    private var emptyAnswer: String {
        #"{"schema": "pi-chains-usage/1", "checkedAt": "2026-12-13T17:59:30.000Z", "logins": []}"#
    }

    func testBuiltProgramGivesTheReaderNoInputEvenWhenItsOwnStandardInputHasText() throws {
        let folder = try temporaryFolder()
        let record = folder.appendingPathComponent("reader-stdin.txt")
        try installStdinRecordingReader(in: folder, record: record)
        let configFile = try writeConfig(in: folder, hidden: nil)

        let output = try run(
            executable: builtProgram, arguments: [configFile.path], environment: [:],
            standardInput: Data("text waiting on the program's standard input".utf8))

        _ = try Snapshot.decode(output)
        XCTAssertEqual(try String(contentsOf: record, encoding: .utf8), "",
                       "the reader runs with no input, whatever the program was given")
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-snapshot-program-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Writes `text` as the answer the stand-in reader prints.
    private func writeAnswer(_ text: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("answer.json")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Writes the settings file naming `folder/auth.json` as the sign-in
    /// file, with `hidden` as the raw JSON list contents and `links`
    /// as a raw JSON array when either is given.
    private func writeConfig(in folder: URL, hidden: String?, links: String? = nil) throws -> URL {
        let authFile = folder.appendingPathComponent("auth.json")
        try Data("{}".utf8).write(to: authFile)
        let configFile = folder.appendingPathComponent("config.json")
        let hiddenField = hidden.map { ", \"hidden\": [\($0)]" } ?? ""
        let linksField = links.map { ", \"links\": \($0)" } ?? ""
        try Data(#"{"piAuthFile": "\#(authFile.path)"\#(hiddenField)\#(linksField)}"#.utf8)
            .write(to: configFile)
        return configFile
    }

    /// A stand-in reader at the one place usage-bar looks for it, inside
    /// the pi folder `folder`: it records its arguments as JSON at
    /// `argsLog` and prints the answer file's bytes, as the reader does.
    private func installStandInReader(in folder: URL, answerFile: URL, argsLog: URL) throws {
        let reader = folder
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains/bin/pi-chains-usage.mjs")
        try FileManager.default.createDirectory(
            at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        import { readFileSync, writeFileSync } from "node:fs";
        writeFileSync(\(quoted(argsLog.path)), JSON.stringify(process.argv.slice(2)));
        process.stdout.write(readFileSync(\(quoted(answerFile.path)), "utf8"));
        """
        try Data(script.utf8).write(to: reader)
    }

    /// A stand-in reader at the one place usage-bar looks for it that
    /// records everything it reads on its standard input at `record`,
    /// then prints the committed reader answer.
    private func installStdinRecordingReader(in folder: URL, record: URL) throws {
        let reader = folder
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains/bin/pi-chains-usage.mjs")
        try FileManager.default.createDirectory(
            at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        import { readFileSync, writeFileSync } from "node:fs";
        writeFileSync(\(quoted(record.path)), readFileSync(0, "utf8"));
        process.stdout.write(readFileSync(\(quoted(fixture("pi-chains-usage.json").path)), "utf8"));
        """
        try Data(script.utf8).write(to: reader)
    }

    private func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func recordedArguments(_ argsLog: URL) throws -> [String] {
        let data = try Data(contentsOf: argsLog)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String])
    }

    /// Field-by-field equality of two Snapshot documents: structure and
    /// strings exact, numbers to a billionth (a balance's remainder read
    /// from the reader and one subtracted by the old builder differ in
    /// the last bits), ignoring the run's own `generatedAt`, a figures
    /// item's countdown text and colour, and a meters subtitle's age,
    /// which depends on the run's time against the fixture's checkedAt
    /// times (see the field-by-field test above).
    private func assertMatchesExpected(_ actual: Data, expected: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        /// A meters subtitle without its age: "Max \u{00B7} 8m old" becomes
        /// "Max", and an age standing alone ("8m old") becomes nil, so the
        /// key goes. A subtitle ending in words that are no age is left.
        func strippingAge(from subtitle: String) -> String? {
            guard subtitle.hasSuffix(" old") else { return subtitle }
            let beforeOld = subtitle.dropLast(4)
            var base: String?
            var ageToken = beforeOld[...]
            if let dot = beforeOld.lastIndex(of: "\u{00B7}"),
               dot != beforeOld.startIndex, dot != beforeOld.index(before: beforeOld.endIndex) {
                let beforeDot = beforeOld.index(before: dot)
                let afterDot = beforeOld.index(after: dot)
                guard beforeOld[beforeDot] == " ", beforeOld[afterDot] == " " else { return subtitle }
                base = String(beforeOld[..<beforeDot])
                ageToken = beforeOld[beforeOld.index(after: afterDot)...]
            }
            let minutes = ageToken.dropLast()
            let isAge = ageToken.hasSuffix("m") && (
                (minutes.contains("h")
                    ? minutes.split(separator: "h", omittingEmptySubsequences: false)
                        .allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isNumber } }
                    : !minutes.isEmpty && minutes.allSatisfy { $0.isNumber })
            )
            return isAge ? base : subtitle
        }
        func stripped(_ data: Data) throws -> Any {
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var copy = root
            copy["generatedAt"] = nil
            if var sections = copy["sections"] as? [[String: Any]] {
                for index in sections.indices where sections[index]["kind"] as? String == "meters" {
                    if let subtitle = sections[index]["subtitle"] as? String {
                        if let strippedSubtitle = strippingAge(from: subtitle) {
                            sections[index]["subtitle"] = strippedSubtitle
                        } else {
                            sections[index]["subtitle"] = nil
                        }
                    }
                }
                for index in sections.indices where sections[index]["kind"] as? String == "figures" {
                    guard var items = sections[index]["items"] as? [[String: Any]] else { continue }
                    for itemIndex in items.indices {
                        if var value = items[itemIndex]["value"] as? [String: Any] {
                            // Text and colour both count down to the
                            // expiry from the run's time (see above).
                            value["text"] = nil
                            value["color"] = nil
                            items[itemIndex]["value"] = value
                        }
                    }
                    sections[index]["items"] = items
                }
                copy["sections"] = sections
            }
            return copy
        }
        func compare(_ path: String, _ a: Any, _ b: Any) {
            switch (a, b) {
            case let (left as [String: Any], right as [String: Any]):
                XCTAssertEqual(Set(left.keys), Set(right.keys), "\(path): keys", file: file, line: line)
                for key in left.keys.sorted() {
                    if let l = left[key], let r = right[key] { compare("\(path).\(key)", l, r) }
                }
            case let (left as [Any], right as [Any]):
                XCTAssertEqual(left.count, right.count, "\(path): count", file: file, line: line)
                for index in left.indices where index < right.count {
                    compare("\(path)[\(index)]", left[index], right[index])
                }
            case let (left as NSNumber, right as NSNumber):
                XCTAssertEqual(left.doubleValue, right.doubleValue, accuracy: 1e-9, "\(path)", file: file, line: line)
            default:
                XCTAssertEqual(String(describing: a), String(describing: b), "\(path)", file: file, line: line)
            }
        }
        compare("$", try stripped(actual), try stripped(expected))
    }

    private func run(
        executable: URL, arguments: [String], environment: [String: String],
        standardInput: Data? = nil
    ) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let inputPipe = Pipe()
        if standardInput != nil {
            process.standardInput = inputPipe
        }
        try process.run()
        if let standardInput {
            inputPipe.fileHandleForWriting.write(standardInput)
            try inputPipe.fileHandleForWriting.close()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertFalse(data.isEmpty)
        return data
    }
}
