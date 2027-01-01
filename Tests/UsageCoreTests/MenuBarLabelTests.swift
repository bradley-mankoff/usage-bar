import XCTest
@testable import UsageCore

/// The menu bar label text: the configured provider's first windows, in
/// the reader's window ids, as percents.
final class MenuBarLabelTests: XCTestCase {
    func testMenuBarShowsTheConfiguredProvidersFirstTwoWindows() {
        let text = MenuBarLabel.text(
            provider: .openCodeGo,
            windows: [
                UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.12, resetsAt: nil),
                UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.40, resetsAt: nil),
                UsageWindow(id: "monthly", label: "Monthly", usedFraction: 0.72, resetsAt: nil),
            ],
            firstFetchDone: true
        )
        XCTAssertEqual(text, "12% \u{00B7} 40%")
    }

    func testMenuBarTextShowsClaudeFiveHourThenWeeklyPercent() {
        let text = MenuBarLabel.text(
            provider: .claude, windows: claudeWindows(fiveHour: 0.12, weekly: 0.40),
            firstFetchDone: true
        )
        XCTAssertEqual(text, "12% \u{00B7} 40%")
    }

    func testMenuBarTextForTokenHarborIsItsWeeklyPercent() {
        let text = MenuBarLabel.text(
            provider: .tokenHarbor,
            windows: [UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.16, resetsAt: nil)],
            firstFetchDone: true
        )
        XCTAssertEqual(text, "16%")
    }

    func testMenuBarTextKeepsOneDecimalBelowTenPercent() {
        let text = MenuBarLabel.text(
            provider: .claude, windows: claudeWindows(fiveHour: 0.045, weekly: 0.40),
            firstFetchDone: true
        )
        XCTAssertEqual(text, "4.5% \u{00B7} 40%")
    }

    func testMenuBarTextShowsTheOneClaudeWindowPresent() {
        let fiveHourOnly = MenuBarLabel.text(
            provider: .claude, windows: claudeWindows(fiveHour: 0.12),
            firstFetchDone: true
        )
        let weeklyOnly = MenuBarLabel.text(
            provider: .claude, windows: claudeWindows(weekly: 0.40),
            firstFetchDone: true
        )
        XCTAssertEqual(fiveHourOnly, "12%")
        XCTAssertEqual(weeklyOnly, "40%")
    }

    func testMenuBarTextWithoutClaudeWindows() {
        XCTAssertEqual(MenuBarLabel.text(provider: .claude, windows: nil, firstFetchDone: false), "\u{2026}")
        XCTAssertEqual(MenuBarLabel.text(provider: .claude, windows: nil, firstFetchDone: true), "?")
        XCTAssertEqual(MenuBarLabel.text(provider: .claude, windows: [], firstFetchDone: true), "?")
    }

    private func claudeWindows(fiveHour: Double? = nil, weekly: Double? = nil) -> [UsageWindow] {
        var windows: [UsageWindow] = []
        if let fiveHour {
            windows.append(UsageWindow(
                id: "five_hour", label: "5 Hour", usedFraction: fiveHour, resetsAt: nil
            ))
        }
        if let weekly {
            windows.append(UsageWindow(
                id: "weekly", label: "Weekly", usedFraction: weekly, resetsAt: nil
            ))
        }
        return windows
    }
}
