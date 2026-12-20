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
/// status page reads. A fixed poll stands in for the providers (the
/// system's edge); a temporary home folder stands in for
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
    /// by hand, with `poll` standing in for the providers and its own
    /// model to read the handed Snapshot from.
    private func makeStore(
        home: URL, config: Config, poll: @escaping @Sendable (Config) async -> Poll
    ) -> (store: UsageStore, model: BarSnapshotModel) {
        let model = BarSnapshotModel()
        let store = UsageStore(
            config: config,
            settingsFile: home.appendingPathComponent("config.json"),
            snapshotFile: SnapshotFile(homeDirectory: home),
            poll: poll,
            model: model,
            startsAutomatically: false
        )
        return (store, model)
    }

    /// Before the first poll answers, the menu bar item already shows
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
            poll: { _ in Poll() }
        )

        XCTAssertEqual(store.model.snapshot?.label.text, "\u{2026}")
    }

    /// The poll the refresh tests drive: Claude's two windows, the
    /// five-hour one resetting at a time with a fraction of a second,
    /// and OpenRouter's credits.
    private func pollWithFractionalReset() -> Poll {
        Poll(
            claude: .success(SubscriptionUsage(name: "Claude", plan: "Max", windows: [
                // A reset time with a fraction of a second: it must
                // come back from the Snapshot file equal to the
                // Snapshot handed to the renderer, not a millisecond
                // apart.
                UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.12, resetsAt: Date(timeIntervalSince1970: 1_792_798_913.456789)),
                UsageWindow(id: "seven_day", label: "Weekly", usedFraction: 0.40, resetsAt: nil),
            ])),
            openCodeGo: nil,
            openRouter: [LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37)))],
            codexSeats: []
        )
    }

    /// A store over a temporary home, asked once with
    /// `pollWithFractionalReset`, ready for a test to read.
    private func refreshedStore() async -> (model: BarSnapshotModel, snapshotFile: SnapshotFile) {
        let home = temporaryHome()
        let poll = pollWithFractionalReset()
        let (store, model) = makeStore(
            home: home,
            config: Config(
                providers: [.claude, .openRouter], menuBar: .claude,
                piAuthFile: home.appendingPathComponent("auth.json"),
                refreshSeconds: 60,
                links: [Config.Link(title: "OpenAI usage", url: URL(string: "https://example.com/usage")!)]
            ),
            poll: { _ in poll }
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
