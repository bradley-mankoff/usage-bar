import XCTest
import Foundation
@testable import UsageCore

/// The Token Harbor provider at its seams: the recorded allowance answer
/// parsed into the Pass's one weekly window, the login found by address in
/// pi's model list beside the configured auth file, and the key read as pi
/// reads it. No test calls Token Harbor or runs the real key command.
final class TokenHarborTests: XCTestCase {
    // MARK: - The recorded allowance answer

    func testRecordedAllowanceAnswerIsOneWeeklyWindow() throws {
        let usage = try TokenHarbor.parse(Data(contentsOf: fixture("tokenharbor-allowance.json")))

        XCTAssertEqual(usage.windows.map(\.id), ["weekly"])
    }

    func testRecordedAllowanceAnswerIs16PercentUsed() throws {
        let usage = try TokenHarbor.parse(Data(contentsOf: fixture("tokenharbor-allowance.json")))

        XCTAssertEqual(
            try XCTUnwrap(usage.windows.first?.usedFraction), 0.16, accuracy: 1e-9)
    }

    func testRecordedAllowanceWindowResetsAtTheRecordedResetTime() throws {
        let usage = try TokenHarbor.parse(Data(contentsOf: fixture("tokenharbor-allowance.json")))

        XCTAssertEqual(
            usage.windows.first?.resetsAt,
            ISO8601DateFormatter().date(from: "2026-12-27T01:52:31Z")
        )
    }

    func testTheFreeModelAllowanceIsNotShown() throws {
        // The answer also carries used_pct and exhausted for the free models;
        // the Pass's weekly window is the only one shown.
        let usage = try TokenHarbor.parse(Data(contentsOf: fixture("tokenharbor-allowance.json")))

        XCTAssertEqual(usage.windows.count, 1)
    }

    func testThePlanNameIsTheCardSubtitle() throws {
        let usage = try TokenHarbor.parse(Data(contentsOf: fixture("tokenharbor-allowance.json")))

        XCTAssertEqual(usage.plan, "Agent Pass")
    }

    // MARK: - Finding logins in pi's model list

    func testEveryProviderAtATokenHarborAddressIsOneLoginNamedByItsPiProviderName() throws {
        let logins = try fixtureLogins()

        XCTAssertEqual(logins.map(\.name).sorted(), ["harbor-two", "tokenharbor"])
    }

    func testAProviderAtAnyOtherAddressIsNotATokenHarborLogin() throws {
        let names = try fixtureLogins().map(\.name)

        XCTAssertFalse(names.contains("openrouter"))
        XCTAssertFalse(names.contains("lookalike"), "an address that only starts like Token Harbor's is not one")
    }

    // MARK: - Reading the key as pi reads it

    func testACommandValueRunsAsAShellCommandAndItsOutputIsTheKey() throws {
        var ranCommand: String?
        let logins = try logins(
            models: #"{"providers": {"tokenharbor": {"baseUrl": "https://tokenharbor.ai/v1", "apiKey": "!echo command-key"}}}"#,
            shell: { command in
                ranCommand = command
                return "command-key"
            }
        )

        XCTAssertEqual(ranCommand, "echo command-key", "the value after ! is the command")
        XCTAssertEqual(logins.first?.key, "command-key")
    }

    func testAnEnvironmentVariableNameReadsThatVariable() throws {
        let logins = try logins(
            models: #"{"providers": {"tokenharbor": {"baseUrl": "https://tokenharbor.ai/v1", "apiKey": "TOKENHARBOR_KEY"}}}"#,
            env: ["TOKENHARBOR_KEY": "env-key"]
        )

        XCTAssertEqual(logins.first?.key, "env-key")
    }

    func testAnyOtherValueIsTheKeyItself() throws {
        let logins = try logins(
            models: #"{"providers": {"tokenharbor": {"baseUrl": "https://tokenharbor.ai/v1", "apiKey": "literal-key"}}}"#
        )

        XCTAssertEqual(logins.first?.key, "literal-key")
    }

    func testAnApiKeyEntryInPisAuthFileWinsOverTheModelList() throws {
        let logins = try logins(
            models: #"{"providers": {"tokenharbor": {"baseUrl": "https://tokenharbor.ai/v1", "apiKey": "model-list-key"}}}"#,
            auth: #"{"tokenharbor": {"type": "api_key", "key": "auth-key"}}"#
        )

        XCTAssertEqual(logins.first?.key, "auth-key")
    }

    func testAFailingKeyCommandIsNotALogin() throws {
        let logins = try logins(
            models: #"{"providers": {"tokenharbor": {"baseUrl": "https://tokenharbor.ai/v1", "apiKey": "!false"}}}"#,
            shell: { _ in nil }
        )

        XCTAssertTrue(logins.isEmpty)
    }

    // MARK: - Helpers

    /// The Token Harbor logins pi's model list holds in the fixture folder,
    /// beside the fixture auth file.
    private func fixtureLogins() throws -> [PiLogin] {
        let config = try loadConfig(
            #"{"providers": ["tokenharbor"], "piAuthFile": "\#(fixture("tokenharbor/auth.json").path)"}"#)
        let credentials = Credentials.live(
            config: config, keychain: { _ in nil }, env: { _ in nil },
            shell: { _ in nil })
        return TokenHarbor.logins(from: credentials)
    }

    /// Token Harbor logins read from a temporary folder holding `models` as
    /// models.json and `auth` as pi's auth file. `env` and `shell` stand in
    /// for the environment and for running a key command.
    private func logins(
        models: String,
        auth: String = "{}",
        env: [String: String] = [:],
        shell: @escaping (String) -> String? = { _ in nil }
    ) throws -> [PiLogin] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-tokenharbor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let authFile = folder.appendingPathComponent("auth.json")
        try Data(auth.utf8).write(to: authFile)
        try Data(models.utf8).write(to: folder.appendingPathComponent("models.json"))
        let config = Config(
            providers: [], menuBar: .claude,
            piAuthFile: authFile, refreshSeconds: 60, links: [])
        let credentials = Credentials.live(
            config: config, keychain: { _ in nil }, env: { env[$0] }, shell: shell)
        return TokenHarbor.logins(from: credentials)
    }
}
