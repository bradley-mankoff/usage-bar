import XCTest
import Foundation
@testable import UsageCore
import BarSnapshot

/// The running bar's settings pickup, at the refresher seam the app's
/// store uses: replacing the settings file by a rename — as
/// `usage-bar-config set` does — reloads it and asks the reader with
/// the new settings within a few seconds, with no restart. A counting
/// stub stands in for the reader at the system's edge and records the
/// config each ask was made with.
final class SettingsReloadTests: XCTestCase {
    func testReplacingTheSettingsFileByRenameReloadsItAndAsksWithTheNewSettings() async throws {
        let folder = try makeTemporaryFolder(named: "usage-bar-settings-reload")
        let home = try makeTemporaryFolder(named: "usage-bar-settings-home")

        let authPath = folder.appendingPathComponent("auth.json").path
        let configFile = folder.appendingPathComponent("config.json")
        try writeSettings(to: configFile, authPath: authPath,
                          providers: [.claude], menuBar: .claude, refreshSeconds: 60)

        let askedConfigs = Locked<[Config]>([])
        let outcomes = Locked<[SnapshotRefresher.Outcome]>([])
        let refresher = SnapshotRefresher(
            config: Config.load(from: configFile),
            snapshotFile: SnapshotFile(homeDirectory: home),
            fetch: { config, _ in
                askedConfigs.mutate { $0.append(config) }
                return .success(PiChainsAnswer(checkedAt: nil, logins: []))
            }
        )
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        _ = await refresher.refresh(now: start)
        XCTAssertEqual(askedConfigs.value.first?.providers, [.claude])

        await refresher.startWatchingSettingsFile(
            configFile, now: { Date() },
            onOutcome: { outcome in outcomes.mutate { $0.append(outcome) } }
        )

        // Replace the settings file by a rename, as the config program's
        // atomic write does.
        let replacement = folder.appendingPathComponent(".config.json.tmp")
        try writeSettings(to: replacement, authPath: authPath,
                          providers: [.codex], menuBar: .codex, refreshSeconds: 120)
        XCTAssertEqual(rename(replacement.path, configFile.path), 0)

        // The watcher settles briefly, then reloads and asks at once:
        // within a few seconds the new settings were asked with.
        try await waitUntil { !outcomes.value.isEmpty }

        let outcome = try XCTUnwrap(outcomes.value.last, "the store was handed a refresh within a few seconds")
        XCTAssertEqual(outcome.usageSnapshot.snapshot.refreshSeconds, 120,
                       "the Snapshot the store is handed carries the new interval")
        XCTAssertEqual(askedConfigs.value.last?.providers, [.codex],
                       "the reader was asked with the new settings, with no restart")
        XCTAssertEqual(askedConfigs.value.last?.menuBar, .codex)
        XCTAssertEqual(askedConfigs.value.last?.refreshSeconds, 120)
        XCTAssertEqual(askedConfigs.value.last?.piAuthFile.path, authPath)
    }

    func testReloadAsksWithTheNewSettingsEvenWhenAScheduledRefreshIntervenesDuringTheReload() async throws {
        let folder = try makeTemporaryFolder(named: "usage-bar-settings-reload-gap")
        let home = try makeTemporaryFolder(named: "usage-bar-settings-gap-home")

        let authPath = folder.appendingPathComponent("auth.json").path
        let configFile = folder.appendingPathComponent("config.json")
        try writeSettings(to: configFile, authPath: authPath,
                          providers: [.claude], menuBar: .claude, refreshSeconds: 60)
        let newConfigFile = folder.appendingPathComponent("new-config.json")
        try writeSettings(to: newConfigFile, authPath: authPath,
                          providers: [.codex], menuBar: .codex, refreshSeconds: 120)

        let gated = GatedFetch()
        let refresher = SnapshotRefresher(
            config: Config.load(from: configFile),
            snapshotFile: SnapshotFile(homeDirectory: home),
            fetch: { config, refresh in await gated.fetch(config, refresh: refresh) }
        )
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        // A scheduled refresh starts an ask under the old settings; the
        // providers hold their answer.
        let scheduled = Task { await refresher.refresh(now: start) }
        try await waitUntil { gated.count == 1 }
        XCTAssertEqual(gated.configs.first?.providers, [.claude])

        // The settings change mid-ask. The reload must not settle for
        // joining an ask that started under the old settings: it asks
        // with the new settings at once.
        let reload = Task { await refresher.reloadSettings(from: newConfigFile, now: start.addingTimeInterval(10)) }
        try await Task.sleep(nanoseconds: 100_000_000)
        gated.release(.success(answer(claudeFraction: 0.12)))
        // A scheduled (forced) refresh intervenes in the gap between the
        // old ask finishing and the reload asking again.
        let intervening = Task { await refresher.refresh(now: start.addingTimeInterval(20), forceAsk: true) }

        try await waitUntil { gated.count == 2 }
        XCTAssertEqual(gated.configs.last?.providers, [.codex],
                       "the ask after the swap was made with the new settings, not the old ones")
        XCTAssertEqual(gated.configs.last?.refreshSeconds, 120)
        gated.release(.success(answer(claudeFraction: 0.50)))

        let reloadOutcome = await reload.value
        _ = await scheduled.value
        _ = await intervening.value
        XCTAssertEqual(reloadOutcome.usageSnapshot.snapshot.refreshSeconds, 120,
                       "the reload hands back a Snapshot with the new interval")
        XCTAssertEqual(gated.count, 2, "exactly the old ask and the new-settings ask")
        XCTAssertEqual(gated.configs.map(\.providers), [[.claude], [.codex]])
        // The old ask was the scheduled one, so it passed no refresh.
        // The new-settings ask may be the reload's own (no refresh) or
        // the intervening forced refresh's (with one), whichever starts
        // it first after the swap; both are asserted only by count and
        // config above, since which one wins is a race.
        XCTAssertEqual(gated.refreshFlags.first, false,
                       "the scheduled ask under the old settings passes no refresh")
        let held = try XCTUnwrap(reloadOutcome.answer)
        XCTAssertEqual(held.logins.first?.windows.first?.usedFraction, 0.50,
                       "the reload hands back the new-settings answer, not the old ask's answer")
    }

    /// A temporary folder removed when the test ends, named for the test
    /// that holds the settings under it.
    private func makeTemporaryFolder(named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Writes one settings file naming `authPath` as the sign-in file, with
    /// the provider order, the Label's provider and the refresh interval
    /// the test is about.
    private func writeSettings(
        to configFile: URL, authPath: String,
        providers: [Config.Provider], menuBar: Config.Provider, refreshSeconds: Int
    ) throws {
        let providerNames = providers.map { "\"" + $0.rawValue + "\"" }.joined(separator: ", ")
        try Data("{\"providers\": [\(providerNames)], \"menuBar\": \"\(menuBar.rawValue)\", \"piAuthFile\": \"\(authPath)\", \"refreshSeconds\": \(refreshSeconds)}".utf8)
            .write(to: configFile)
    }

    private func answer(claudeFraction: Double) -> PiChainsAnswer {
        PiChainsAnswer(checkedAt: nil, logins: [
            PiChainsAnswer.Login(
                id: "claude", provider: "claude",
                piLogins: ["anthropic", "claude-bridge"], plan: "Max", accountName: nil,
                windows: [
                    PiChainsAnswer.Window(id: "five_hour", usedFraction: claudeFraction, resetsAt: nil, checkedAt: nil),
                ],
                balance: nil,
                check: PiChainsAnswer.Check(state: "good", checkedAt: nil, reason: nil)),
        ])
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<5000 where !condition() {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition(), "condition met within a few seconds")
    }
}
