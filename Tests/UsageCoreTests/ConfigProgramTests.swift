import XCTest
import Foundation
import BarSnapshot
import UsageCore

/// The built `usage-bar-config` program, run as the status page's settings
/// window runs it: `get` prints the settings in bar-config/1, `set` checks
/// and saves a subset of values, and a bad value is refused with nothing
/// changed. The settings file is the system's edge, held in a temporary
/// folder; an optional path argument names it, as with usage-bar-snapshot.
final class ConfigProgramTests: XCTestCase {
    /// The test target depends on the program target, so SwiftPM builds the
    /// program beside this test bundle under `.build/debug`.
    private var builtProgram: URL {
        repoRoot.appendingPathComponent(".build/debug/usage-bar-config")
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UsageCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testGetPrintsFiveFieldsInBarConfig1WithLimitsAndNoSignInPathField() throws {
        let (_, configFile, authPath) = try makeConfigFile(hidden: ["gemini"])

        let (status, output) = try run(arguments: ["get", configFile.path], input: Data())

        XCTAssertEqual(status, 0)
        let document = try SettingsDocument.decode(output)
        XCTAssertEqual(document.schema, "bar-config/1")
        XCTAssertEqual(document.source, "usage-bar")
        XCTAssertEqual(document.fields.map(\.id),
                       ["providers", "hidden", "labelProvider", "refreshSeconds", "links"],
                       "exactly the five fields the settings window offers")

        let providers = try XCTUnwrap(document.fields.first { $0.id == "providers" })
        XCTAssertEqual(providers.name, "Provider order")
        XCTAssertEqual(providers.kind, .choices)
        XCTAssertEqual(providers.value, .choices(["codex", "claude"]),
                       "the order named in the file")
        XCTAssertEqual(providers.choices?.map(\.id),
                       ["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"])

        let hidden = try XCTUnwrap(document.fields.first { $0.id == "hidden" })
        XCTAssertEqual(hidden.name, "Hidden providers")
        XCTAssertEqual(hidden.kind, .choices)
        XCTAssertEqual(hidden.value, .choices(["gemini"]))
        XCTAssertEqual(hidden.help, "Providers never polled or shown, even when they are listed in the order above.")
        XCTAssertEqual(hidden.choices?.map(\.id),
                       ["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"],
                       "every provider is a choice to hide")

        let labelProvider = try XCTUnwrap(document.fields.first { $0.id == "labelProvider" })
        XCTAssertEqual(labelProvider.kind, .choice)
        XCTAssertEqual(labelProvider.value, .choice("codex"))
        XCTAssertEqual(labelProvider.choices?.map(\.id),
                       ["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"])

        let refresh = try XCTUnwrap(document.fields.first { $0.id == "refreshSeconds" })
        XCTAssertEqual(refresh.kind, .number)
        XCTAssertEqual(refresh.value, .number(120))
        XCTAssertEqual(refresh.min, 60)
        XCTAssertEqual(refresh.max, 3600)
        XCTAssertEqual(refresh.step, 1,
                       "the interval is whole seconds only, so the printed document matches the settings in force")
        XCTAssertEqual(refresh.unit, "seconds")
        XCTAssertEqual(refresh.help, "How often the bar asks pi-chains for fresh usage.")

        let links = try XCTUnwrap(document.fields.first { $0.id == "links" })
        XCTAssertEqual(links.kind, .entries)
        XCTAssertEqual(links.entryFields?.map(\.id), ["title", "url"])
        XCTAssertEqual(links.entryFields?.map(\.kind), [.text, .text])
        XCTAssertEqual(links.entryFields?.first { $0.id == "title" }?.pattern,
                       #"\S"#,
                       "a link title must not be blank, or Config.load would drop the saved card")
        XCTAssertEqual(links.entryFields?.first { $0.id == "url" }?.pattern,
                       #"^https?://(?:\[[0-9A-Fa-f:.]*\]|[^\s/?#\[\]%"<>\\^`{|}]|%[0-9A-Fa-f]{2})+(?:[/?#]\S*)?$"#,
                       "a link address must be an http or https address, with no brackets, stray percent signs or characters a host cannot hold")
        XCTAssertEqual(links.value,
                       .entries([["title": .text("Usage page"), "url": .text("https://example.com/usage")]]))

        XCTAssertFalse(String(decoding: output, as: UTF8.self).contains(authPath),
                       "the sign-in file path is never printed as a field")
    }

    func testSetWithGoodValuesExitsZero() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(saved.status, 0)
    }

    func testSetPrintsTheLabelProviderItWasGiven() throws {
        let saved = try runGoodSet()

        let printed = try SettingsDocument.decode(saved.output)
        XCTAssertEqual(printed.fields.first { $0.id == "labelProvider" }?.value, .choice("claude"))
    }

    func testSetPrintsTheRefreshIntervalItWasGiven() throws {
        let saved = try runGoodSet()

        let printed = try SettingsDocument.decode(saved.output)
        XCTAssertEqual(printed.fields.first { $0.id == "refreshSeconds" }?.value, .number(600))
    }

    func testSetPrintsAnUntouchedFieldWithItsValue() throws {
        let saved = try runGoodSet()

        let printed = try SettingsDocument.decode(saved.output)
        XCTAssertEqual(printed.fields.first { $0.id == "providers" }?.value,
                       .choices(["codex", "claude"]), "an untouched field keeps its value")
    }

    func testSetWritesTheLabelProviderAsMenuBar() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(try savedRoot(saved)["menuBar"] as? String, "claude")
    }

    func testSetWritesTheRefreshIntervalInTheFile() throws {
        let saved = try runGoodSet()

        XCTAssertEqual((try savedRoot(saved)["refreshSeconds"] as? NSNumber)?.intValue, 600)
    }

    func testSetKeepsTheProvidersKeyInTheFile() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(try savedRoot(saved)["providers"] as? [String], ["codex", "claude"])
    }

    func testSetKeepsTheSignInPathInTheFile() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(try savedRoot(saved)["piAuthFile"] as? String, saved.authPath,
                       "the sign-in path is kept untouched")
    }

    func testSetKeepsAKeyNoFieldManagesInTheFile() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(try savedRoot(saved)["customKey"] as? String, "keep-me",
                       "a key no field manages is kept untouched")
    }

    func testSetKeepsTheLinkCardsInTheFile() throws {
        let saved = try runGoodSet()

        let links = try XCTUnwrap(try savedRoot(saved)["links"] as? [[String: Any]])
        XCTAssertEqual(links.first?["title"] as? String, "Usage page")
        XCTAssertEqual(links.first?["url"] as? String, "https://example.com/usage")
    }

    func testSetLeavesNoTemporaryFileBehind() throws {
        let saved = try runGoodSet()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saved.folder.path).sorted(),
                       ["config.json"], "the atomic rewrite leaves no temporary file behind")
    }

    func testSetWithOnlyTheLabelProviderKeepsTheRefreshIntervalTheBarRunsWith() throws {
        // A settings file written by hand with 7200 seconds: the bar runs at the
        // most an hour, so the interval it runs with is what Config reads now.
        let (_, configFile, _) = try makeConfigFile(refreshSeconds: 7200)

        let (status, _) = try run(
            arguments: ["set", configFile.path],
            input: Data(#"{"schema":"bar-config/1","values":{"labelProvider":"claude"}}"#.utf8)
        )

        XCTAssertEqual(status, 0)
        XCTAssertEqual(Config.load(from: configFile).refreshSeconds, 3600,
                       "saving only the Label leaves the interval at the hour the bar runs with")
    }

    func testSetRefusesAProviderOutsideTheChoicesAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"providers":["not-a-provider"]}}"#)

        XCTAssertEqual(refusal.field, "providers")
        XCTAssertTrue(refusal.text.contains("providers"), "the one sentence names the field")
    }

    func testSetWritesTheHiddenProvidersInTheFile() throws {
        let (_, configFile, _) = try makeConfigFile()

        let (status, _) = try run(
            arguments: ["set", configFile.path],
            input: Data(#"{"schema":"bar-config/1","values":{"hidden":["gemini","tokenharbor"]}}"#.utf8)
        )

        XCTAssertEqual(status, 0)
        let root = try savedRoot(of: configFile)
        XCTAssertEqual(root["hidden"] as? [String], ["gemini", "tokenharbor"])
    }

    func testHiddenAcceptedBySetIsShownByTheNextGet() throws {
        let (_, configFile, _) = try makeConfigFile()
        let setResult = try run(
            arguments: ["set", configFile.path],
            input: Data(#"{"schema":"bar-config/1","values":{"hidden":["gemini"]}}"#.utf8)
        )
        XCTAssertEqual(setResult.status, 0)

        let (getStatus, getOutput) = try run(arguments: ["get", configFile.path], input: Data())

        XCTAssertEqual(getStatus, 0)
        let document = try SettingsDocument.decode(getOutput)
        XCTAssertEqual(document.fields.first { $0.id == "hidden" }?.value, .choices(["gemini"]))
    }

    func testSetRefusesAProviderOutsideTheHiddenChoicesAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"hidden":["not-a-provider"]}}"#)

        XCTAssertEqual(refusal.field, "hidden")
        XCTAssertTrue(refusal.text.contains("hidden"), "the one sentence names the field")
    }

    func testSetRefusesAnIntervalUnderSixtyAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"refreshSeconds":30}}"#)

        XCTAssertEqual(refusal.field, "refreshSeconds")
        XCTAssertTrue(refusal.text.contains("refreshSeconds"), "the one sentence names the field")
    }

    func testSetRefusesALinkWhoseAddressIsNotHttpOrHttpsAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(Self.linkWithFtpAddress)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("links"), "the one sentence names the field")
        XCTAssertTrue(refusal.text.contains("url"), "and the entry field inside it")
    }

    func testALinkAddressRefusalSaysItMustBeHttpOrHttpsInPlainWords() throws {
        let refusal = try runSetExpectingRefusal(Self.linkWithFtpAddress)

        XCTAssertTrue(refusal.text.contains("must be an http or https address"),
                      "the refusal speaks the address field's own plain words")
    }

    func testALinkAddressRefusalQuotesNoRegularExpression() throws {
        let refusal = try runSetExpectingRefusal(Self.linkWithFtpAddress)

        XCTAssertFalse(refusal.text.contains("https?"),
                       "the regular expression is never quoted in a refusal")
        XCTAssertFalse(refusal.text.contains(#"[^\s]"#),
                       "the regular expression is never quoted in a refusal")
    }

    func testSetRefusesALinkWithAnEmptyTitleAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"links":[{"title":"","url":"https://example.com"}]}}"#)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("links"), "the one sentence names the field")
        XCTAssertTrue(refusal.text.contains("title"), "and the entry field inside it")
    }

    func testSetRefusesALinkWithASpacesOnlyTitleAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"links":[{"title":"   ","url":"https://example.com"}]}}"#)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("links"), "the one sentence names the field")
        XCTAssertTrue(refusal.text.contains("title"), "and the entry field inside it")
    }

    func testSetRefusesAFractionalRefreshIntervalAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"refreshSeconds":100.5}}"#)

        XCTAssertEqual(refusal.field, "refreshSeconds")
        XCTAssertTrue(refusal.text.contains("refreshSeconds"), "the one sentence names the field")
    }

    func testGetAnswersWithStandardInputLeftOpenAndExitsZero() throws {
        let (_, configFile, _) = try makeConfigFile()
        // A pipe whose write end this test keeps open and never closes, as
        // Node's execFile leaves standard input. `get` reads no input, so it
        // must print and exit without waiting for input that never comes.
        let input = Pipe()
        addTeardownBlock { try? input.fileHandleForWriting.close() }

        guard let result = try runWithinSeconds(
            5, arguments: ["get", configFile.path], standardInput: input.fileHandleForReading
        ) else { return }

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(try SettingsDocument.decode(result.output).schema, "bar-config/1")
    }

    func testSetRefusesALinkWhoseAddressBracketsAnUnreadableHostAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"links":[{"title":"A","url":"https://[bad"}]}}"#)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("links"), "the one sentence names the field")
        XCTAssertTrue(refusal.text.contains("must be an http or https address"))
    }

    func testSetRefusesALinkWhoseAddressHasAMalformedPercentEscapeAndChangesNothing() throws {
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"links":[{"title":"A","url":"https://a%zz"}]}}"#)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("links"), "the one sentence names the field")
        XCTAssertTrue(refusal.text.contains("must be an http or https address"))
    }

    func testSetRefusesALinkWhoseAddressUsageBarCannotReadAndChangesNothing() throws {
        // The pattern lets this through, but URL(string:) cannot read it, so
        // Config.load would drop the card. Set must refuse it before saving.
        let refusal = try runSetExpectingRefusal(
            #"{"schema":"bar-config/1","values":{"links":[{"title":"A","url":"https://ex:ample.com"}]}}"#)

        XCTAssertEqual(refusal.field, "links")
        XCTAssertTrue(refusal.text.contains("must be an http or https address"))
    }

    func testALinkAcceptedBySetIsShownByTheNextGet() throws {
        let (_, configFile, _) = try makeConfigFile()
        let setResult = try run(
            arguments: ["set", configFile.path],
            input: Data(#"{"schema":"bar-config/1","values":{"links":[{"title":"Usage","url":"https://example.com/usage?view=a%20b"}]}}"#.utf8)
        )
        XCTAssertEqual(setResult.status, 0)

        let (getStatus, getOutput) = try run(arguments: ["get", configFile.path], input: Data())

        XCTAssertEqual(getStatus, 0)
        let document = try SettingsDocument.decode(getOutput)
        let links = try XCTUnwrap(document.fields.first { $0.id == "links" })
        XCTAssertEqual(links.value,
                       .entries([["title": .text("Usage"), "url": .text("https://example.com/usage?view=a%20b")]]),
                       "a link the set accepted is kept, so the next get shows it")
    }

    // MARK: - Helpers

    /// Runs the program with `standardInput` as its standard input and waits
    /// at most `seconds` for it to exit. A program still running at the
    /// deadline is terminated and the test fails, and nil is returned.
    private func runWithinSeconds(
        _ seconds: Double, arguments: [String], standardInput: FileHandle
    ) throws -> (status: Int32, output: Data)? {
        let (process, outputPipe) = makeProcess(arguments: arguments)
        process.standardInput = standardInput
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        guard exited.wait(timeout: .now() + seconds) == .success else {
            process.terminate()
            XCTFail("usage-bar-config did not exit within \(Int(seconds)) seconds while standard input was left open")
            return nil
        }
        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, output)
    }

    /// The outcome of one `set` that changes the Label and the refresh
    /// interval and leaves the rest of the file alone: the folder, the file,
    /// the sign-in path it names, and the program's exit status and output.
    private struct GoodSet {
        let folder: URL
        let configFile: URL
        let authPath: String
        let status: Int32
        let output: Data
    }

    /// Runs `set` on a fresh settings file with the one good input every
    /// test of a good `set` shares.
    private func runGoodSet() throws -> GoodSet {
        let (folder, configFile, authPath) = try makeConfigFile()
        let (status, output) = try run(
            arguments: ["set", configFile.path],
            input: Data(#"{"schema":"bar-config/1","values":{"labelProvider":"claude","refreshSeconds":600}}"#.utf8)
        )
        return GoodSet(folder: folder, configFile: configFile, authPath: authPath, status: status, output: output)
    }

    /// The settings file after a `set`, read back as the JSON object it holds.
    private func savedRoot(_ saved: GoodSet) throws -> [String: Any] {
        try savedRoot(of: saved.configFile)
    }

    /// One settings file, read back as the JSON object it holds.
    private func savedRoot(of configFile: URL) throws -> [String: Any] {
        try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: configFile)) as? [String: Any])
    }

    /// A `set` input whose one link has an address that is not http or
    /// https, so the `url` entry field refuses it.
    private static let linkWithFtpAddress =
        #"{"schema":"bar-config/1","values":{"links":[{"title":"Bad","url":"ftp://example.com"}]}}"#

    /// Runs `set` with `input` against a fresh settings file and checks the
    /// refusal every bad value shares: exit 1, one plain sentence, and the
    /// file unchanged. Returns the refusal so each test can name the field
    /// it is about.
    private func runSetExpectingRefusal(_ input: String) throws -> SettingsRefusal {
        let (_, configFile, _) = try makeConfigFile()
        let before = try Data(contentsOf: configFile)

        let (status, output) = try run(
            arguments: ["set", configFile.path],
            input: Data(input.utf8)
        )

        XCTAssertEqual(status, 1)
        let refusal = try refusal(in: output)
        XCTAssertTrue(refusal.text.hasSuffix("."), "the refusal is one plain sentence")
        XCTAssertEqual(refusal.text.components(separatedBy: ".").filter { !$0.isEmpty }.count, 1)
        XCTAssertEqual(try Data(contentsOf: configFile), before, "the file is unchanged")
        return refusal
    }

    /// A temporary settings file with every key the app reads, plus a key no
    /// field manages. Returns the folder, the file and its sign-in path.
    private func makeConfigFile(
        refreshSeconds: Int = 120, hidden: [String] = []
    ) throws -> (folder: URL, configFile: URL, authPath: String) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-config-program-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let authPath = folder.appendingPathComponent("auth.json").path
        let configFile = folder.appendingPathComponent("config.json")
        let hiddenJSON = hidden.map { "\"\($0)\"" }.joined(separator: ", ")
        try Data("{\"providers\": [\"codex\", \"claude\"], \"hidden\": [\(hiddenJSON)], \"menuBar\": \"codex\", \"piAuthFile\": \"\(authPath)\", \"refreshSeconds\": \(refreshSeconds), \"links\": [{\"title\": \"Usage page\", \"url\": \"https://example.com/usage\"}], \"customKey\": \"keep-me\"}".utf8).write(to: configFile)
        return (folder, configFile, authPath)
    }

    private func refusal(in output: Data) throws -> SettingsRefusal {
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: output) as? [String: Any],
            "the output is one JSON object")
        XCTAssertEqual(root["schema"] as? String, "bar-config/1")
        let error = try XCTUnwrap(root["error"] as? [String: Any], "the output carries the refusal")
        return SettingsRefusal(
            field: error["field"] as? String,
            text: try XCTUnwrap(error["text"] as? String))
    }

    /// The built program, ready to run with `arguments`, its standard output
    /// piped back to the test and its standard error discarded.
    private func makeProcess(arguments: [String]) -> (process: Process, output: Pipe) {
        let process = Process()
        process.executableURL = builtProgram
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        return (process, outputPipe)
    }

    private func run(arguments: [String], input: Data) throws -> (status: Int32, output: Data) {
        let (process, outputPipe) = makeProcess(arguments: arguments)
        if !input.isEmpty {
            let inputPipe = Pipe()
            process.standardInput = inputPipe
            let writer = DispatchQueue.global()
            writer.async {
                try? inputPipe.fileHandleForWriting.write(contentsOf: input)
                try? inputPipe.fileHandleForWriting.close()
            }
        }
        try process.run()
        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}
