import XCTest
import Foundation
@testable import UsageCore

/// Every test here loads a config the way the app does: from a JSON file.
final class ConfigTests: XCTestCase {
    func testWithNoConfigFileEveryProviderShowsInItsUsualOrder() {
        let config = Config.load(from: missingConfigFile())

        XCTAssertEqual(config.shownProviders,
                       [.claude, .openCodeGo, .gemini, .museCode, .codex, .openRouter, .tokenHarbor])
    }

    func testWithNoConfigFileTheBarLabelsItselfWithClaude() {
        let config = Config.load(from: missingConfigFile())

        XCTAssertEqual(config.menuBar, .claude)
    }

    func testWithNoConfigFilePiAuthFileDefaultsToPisUsualPath() {
        let config = Config.load(from: missingConfigFile())

        XCTAssertEqual(config.piAuthFile.path, NSHomeDirectory() + "/.pi/agent/auth.json")
    }

    func testWithNoConfigFileTheBarRefreshesEveryMinute() {
        let config = Config.load(from: missingConfigFile())

        XCTAssertEqual(config.refreshSeconds, 60)
    }

    func testWithNoConfigFileTheBarShowsNoLink() {
        let config = Config.load(from: missingConfigFile())

        XCTAssertEqual(config.links, [])
    }

    /// A path under the temporary directory that nothing is written to, so
    /// `Config.load` sees the no-file case.
    private func missingConfigFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-\(UUID().uuidString).json")
    }

    func testProvidersComeFromTheConfigInItsOrder() throws {
        let config = try loadConfig(#"{"providers": ["openrouter", "claude"]}"#)

        XCTAssertEqual(config.providers, [.openRouter, .claude])
    }

    func testProvidersOnlySetTheOrderAndEveryOtherProviderFollowsInTheDefaultOrder() throws {
        let config = try loadConfig(#"{"providers": ["claude", "codex"]}"#)

        XCTAssertEqual(config.shownProviders,
                       [.claude, .codex, .openCodeGo, .gemini, .museCode, .openRouter, .tokenHarbor])
    }

    func testHiddenWinsOverProviders() throws {
        let config = try loadConfig(
            #"{"providers": ["claude", "codex"], "hidden": ["codex", "gemini"]}"#)

        XCTAssertEqual(config.shownProviders, [.claude, .openCodeGo, .museCode, .openRouter, .tokenHarbor])
    }

    func testAnEmptyProvidersListMeansNoParticularOrder() throws {
        let config = try loadConfig(#"{"providers": []}"#)

        XCTAssertEqual(config.shownProviders,
                       [.claude, .openCodeGo, .gemini, .museCode, .codex, .openRouter, .tokenHarbor])
    }

    func testThisMacsCurrentSettingsFileStillLoadsAndShowsTokenHarborLast() throws {
        // The settings file on this Mac when the Bead was written: five
        // providers, Claude in the label, a minute's refresh and the Jev link.
        let config = try loadConfig("""
            {"links": [{"title": "Jev", "url": "https://console.typesafe.ai/usage"}],
             "menuBar": "claude",
             "providers": ["claude", "opencode-go", "gemini", "codex", "openrouter"],
             "refreshSeconds": 60}
            """)

        XCTAssertEqual(config.links.map(\.title), ["Jev"],
                       "the file was read, not replaced by the default")
        // The file names five providers; Muse Code, which it does not name,
        // follows them in the default order, before Token Harbor.
        XCTAssertEqual(config.shownProviders,
                       [.claude, .openCodeGo, .gemini, .codex, .openRouter, .museCode, .tokenHarbor])
    }

    func testTokenHarborCanBeNamedInProvidersAndTheLabel() throws {
        let config = try loadConfig(#"{"providers": ["tokenharbor"], "menuBar": "tokenharbor"}"#)

        XCTAssertEqual(config.providers, [.tokenHarbor])
        XCTAssertEqual(config.menuBar, .tokenHarbor)
    }

    func testTheConfigChoosesTheMenuBarProvider() throws {
        let config = try loadConfig(#"{"menuBar": "opencode-go"}"#)

        XCTAssertEqual(config.menuBar, .openCodeGo)
    }

    func testRefreshSecondsComeFromTheConfig() throws {
        let config = try loadConfig(#"{"refreshSeconds": 60}"#)

        XCTAssertEqual(config.refreshSeconds, 60)
    }

    func testARefreshSecondsBelowSixtyReadsAsSixty() throws {
        let config = try loadConfig(#"{"refreshSeconds": 5}"#)

        XCTAssertEqual(config.refreshSeconds, 60)
    }

    func testARefreshSecondsOfThirtyReadsAsSixty() throws {
        let config = try loadConfig(#"{"refreshSeconds": 30}"#)

        XCTAssertEqual(config.refreshSeconds, 60)
    }

    func testARefreshSecondsAboveAnHourReadsAsAnHour() throws {
        let config = try loadConfig(#"{"refreshSeconds": 7200}"#)

        XCTAssertEqual(config.refreshSeconds, 3600)
    }

    func testAConfigMadeInCodeWithAnIntervalAboveAnHourHoldsAnHour() {
        let config = Config(
            providers: [], menuBar: .claude,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: 7200, links: []
        )

        XCTAssertEqual(config.refreshSeconds, 3600)
    }
}
