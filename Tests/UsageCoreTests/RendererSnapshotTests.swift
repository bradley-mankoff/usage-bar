import XCTest
import Foundation
import BarSnapshot
import BarKitUI
@testable import UsageCore
@testable import UsageBar

/// The Snapshot handed to bar-kit's renderer is the Snapshot written to
/// the Snapshot file after the same refresh: the app hands its held
/// Snapshot to bar-kit's model object in memory, and that value — not a
/// rebuilt or older one — is what the Label and Popup draw and what the
/// status page reads. A fixed reader answer stands in for the reader
/// (the system's edge); a temporary home folder stands in for
/// `~/.local/state/bars`.
@MainActor
final class RendererSnapshotTests: XCTestCase {
    /// A temporary home folder for one test, removed when the test ends.
    private func temporaryHome() -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-renderer-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    /// A store that does not start itself, so a test drives `refresh`
    /// by hand, with `fetch` standing in for the reader and its own
    /// model to read the handed Snapshot from.
    private func makeStore(
        home: URL, config: Config,
        fetch: @escaping @Sendable (Config, Bool) async -> Result<PiChainsAnswer, PiChainsReaderError>
    ) -> (store: UsageStore, model: BarSnapshotModel) {
        let model = BarSnapshotModel()
        let store = UsageStore(
            config: config,
            settingsFile: home.appendingPathComponent("config.json"),
            snapshotFile: SnapshotFile(homeDirectory: home),
            fetch: fetch,
            model: model,
            startsAutomatically: false
        )
        return (store, model)
    }

    /// Before the first ask answers, the menu bar item already shows
    /// the ellipsis it showed before bar-kit: a blank item cannot be
    /// clicked, so Quit would be unreachable until the first refresh.
    func testLabelIsEllipsisBeforeTheFirstPoll() {
        let home = temporaryHome()
        let (store, _) = makeStore(
            home: home,
            config: Config(
                providers: [.claude], menuBar: .claude,
                piAuthFile: home.appendingPathComponent("auth.json"),
                refreshSeconds: 60, links: []
            ),
            fetch: { _, _ in .success(PiChainsAnswer(checkedAt: nil, logins: [])) }
        )

        XCTAssertEqual(store.model.snapshot?.label.text, "\u{2026}")
    }

    /// The answer the refresh tests drive: Claude's two windows, the
    /// five-hour one resetting at a time with a fraction of a second,
    /// and OpenRouter's balance.
    private func answerWithFractionalReset() -> PiChainsAnswer {
        PiChainsAnswer(checkedAt: nil, logins: [
            PiChainsAnswer.Login(
                id: "claude", provider: "claude",
                piLogins: ["anthropic", "claude-bridge"], plan: "Max", accountName: nil,
                windows: [
                    // A reset time with a fraction of a second: it must
                    // come back from the Snapshot file equal to the
                    // Snapshot handed to the renderer, not a millisecond
                    // apart.
                    PiChainsAnswer.Window(id: "five_hour", usedFraction: 0.12, resetsAt: Date(timeIntervalSince1970: 1_792_798_913.456789), checkedAt: nil),
                    PiChainsAnswer.Window(id: "weekly", usedFraction: 0.40, resetsAt: nil, checkedAt: nil),
                ],
                balance: nil,
                check: PiChainsAnswer.Check(state: "good", checkedAt: nil, reason: nil)),
            PiChainsAnswer.Login(
                id: "openrouter:openrouter", provider: "openrouter",
                piLogins: ["openrouter"], plan: nil, accountName: nil,
                windows: [],
                balance: PiChainsAnswer.Balance(remaining: 16.63, totalCredits: 20, totalUsage: 3.37, checkedAt: nil),
                check: PiChainsAnswer.Check(state: "good", checkedAt: nil, reason: nil)),
        ])
    }

    /// A store over a temporary home, asked once with
    /// `answerWithFractionalReset`, ready for a test to read.
    private func refreshedStore() async -> (model: BarSnapshotModel, snapshotFile: SnapshotFile) {
        let home = temporaryHome()
        let answer = answerWithFractionalReset()
        let (store, model) = makeStore(
            home: home,
            config: Config(
                providers: [.claude, .openRouter], menuBar: .claude,
                piAuthFile: home.appendingPathComponent("auth.json"),
                refreshSeconds: 60,
                links: [Config.Link(title: "OpenAI usage", url: URL(string: "https://example.com/usage")!)]
            ),
            fetch: { _, _ in .success(answer) }
        )
        await store.refresh(forceAsk: true)
        return (model, SnapshotFile(homeDirectory: home))
    }

    func testSnapshotHandedToTheRendererEqualsTheSnapshotFileAfterTheSameRefresh() async throws {
        let (model, snapshotFile) = await refreshedStore()
        let writtenToFile = try Snapshot.decode(
            Data(contentsOf: snapshotFile.url(forSource: "usage-bar")))
        let handedToRenderer = try XCTUnwrap(model.snapshot, "the refresh handed a Snapshot to bar-kit's model")

        XCTAssertEqual(handedToRenderer, writtenToFile)
    }

    func testLabelStaysTheSameTwoPercentsAfterTheRefresh() async throws {
        let (model, _) = await refreshedStore()
        let handedToRenderer = try XCTUnwrap(model.snapshot, "the refresh handed a Snapshot to bar-kit's model")

        XCTAssertEqual(handedToRenderer.label.text, "12% \u{00B7} 40%")
    }
}
