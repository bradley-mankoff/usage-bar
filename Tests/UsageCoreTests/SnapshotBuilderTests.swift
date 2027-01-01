import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The Snapshot builder seam: fixed reader answers and a fixed clock in,
/// one Bar Snapshot out, exactly as the Epic's Spec gives the Snapshot
/// contents.
final class SnapshotBuilderTests: XCTestCase {
    private let now = SnapshotBuilderTests.fixedNow

    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-13T18:00:00Z")!

    // MARK: - Headers and label

    func testSnapshotSchemaIsBarSnapshotVersionOne() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), answer: emptyAnswer())

        XCTAssertEqual(built.snapshot.schema, "bar-snapshot/1")
    }

    func testSnapshotSourceIsUsageBar() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), answer: emptyAnswer())

        XCTAssertEqual(built.snapshot.source, "usage-bar")
    }

    func testSnapshotTitleIsUsage() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), answer: emptyAnswer())

        XCTAssertEqual(built.snapshot.title, "Usage")
    }

    func testSnapshotGeneratedAtIsTheTimeItWasBuilt() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), answer: emptyAnswer())

        XCTAssertEqual(built.snapshot.generatedAt, now)
    }

    func testSnapshotRefreshSecondsIsTheConfiguredInterval() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), answer: emptyAnswer())

        XCTAssertEqual(built.snapshot.refreshSeconds, 60)
    }

    func testLabelEqualsTheMenuBarLabelTodayAndCarriesTheWorseWindowColor() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: answer([claudeLogin(fiveHour: 0.12, weekly: 0.85)])
        )

        XCTAssertEqual(built.snapshot.label.text, "12% \u{00B7} 85%")
        XCTAssertEqual(built.snapshot.label.color, .red)
    }

    func testLabelShowsQuestionMarkWhenTheLabelProviderIsHidden() {
        // The label's provider is hidden, but its login is still in the
        // held answer: the label must not read windows from a hidden
        // provider, so it shows "?" as the README says.
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo], hidden: [.claude], menuBar: .claude),
            answer: answer([claudeLogin(fiveHour: 0.12, weekly: 0.40)])
        )

        XCTAssertEqual(built.snapshot.label.text, "?")
        XCTAssertNil(built.snapshot.label.color)
    }

    func testLabelIsGreenWhenBothMenuBarWindowsAreGreen() {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: answer([claudeLogin(fiveHour: 0.12, weekly: 0.40)])
        )

        XCTAssertEqual(built.snapshot.label.text, "12% \u{00B7} 40%")
        XCTAssertEqual(built.snapshot.label.color, .green)
    }

    func testGeminiLabelIsFiveHourThenWeekly() {
        let built = build(
            config: makeConfig(providers: [.gemini], menuBar: .gemini),
            answer: answer([
                login(
                    provider: "gemini", id: "gemini", piLogins: ["antigravity"],
                    windows: [
                        window("five_hour", fraction: 0.25, resetsAt: now.addingTimeInterval(3 * 3600)),
                        window("weekly", fraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400)),
                    ])
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "25% \u{00B7} 40%")
    }

    func testMuseCodeLabelIsFiveHourThenWeekly() {
        let built = build(
            config: makeConfig(providers: [.museCode], menuBar: .museCode),
            answer: answer([
                login(
                    provider: "muse", id: "muse", piLogins: ["muse-sdk"], plan: "Everyday Usage",
                    windows: [
                        window("five_hour", fraction: 0.25, resetsAt: now.addingTimeInterval(3 * 3600)),
                        window("weekly", fraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400)),
                    ])
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "25% \u{00B7} 40%")
    }

    func testCodexLabelIsTheFirstSeatsFiveHourThenWeekly() {
        let built = build(
            config: makeConfig(providers: [.codex], menuBar: .codex),
            answer: answer([
                codexLogin(
                    email: "a-seat@example.com", login: "codex-a",
                    windows: [
                        window("five_hour", fraction: 0.25, resetsAt: now.addingTimeInterval(3 * 3600)),
                        window("weekly", fraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400)),
                    ])
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "25% \u{00B7} 40%")
    }

    // MARK: - Sections in config order

    func testEverySignedInAccountIsAMetersSectionInConfigOrderWithStableIds() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter, .codex, .openCodeGo, .claude]),
            answer: answer([
                claudeLogin(fiveHour: 0.12, weekly: 0.40),
                login(
                    provider: "opencode-go", id: "opencode-go", piLogins: ["opencode-go"],
                    windows: [window("five_hour", fraction: 0.04)]),
                openRouterLogin("openrouter", totalCredits: 20, totalUsage: 3.37),
                codexLogin(email: "b-seat@example.com", login: "codex-b"),
                codexLogin(email: "a-seat@example.com", login: "openai-codex"),
            ])
        )

        let meters = metersSections(built.snapshot)
        XCTAssertEqual(meters.map(\.id), ["openrouter", "codex:openai-codex", "codex:codex-b", "opencode-go", "claude"])
        XCTAssertEqual(meters.map(\.title), ["OpenRouter", "Codex", "Codex", "OpenCode Go", "Claude"])
        XCTAssertEqual(meters.map(\.subtitle), ["credits", "a-seat@example.com", "b-seat@example.com", nil, "Max"])
    }

    func testClaudeWindowIdsAreTheReaderWindowIds() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.id), ["five_hour", "weekly", "seven_day_opus"])
    }

    func testClaudeWindowNamesAreTheWindowLabels() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.name), ["5 Hour", "Weekly", "Weekly Opus"])
    }

    func testClaudeWindowFractionsAreTheUsedFractions() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.fraction), [0.12, 0.40, 0.90])
    }

    func testClaudeWindowValueTextReadsPercentUsed() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.value.text), ["12% used", "40% used", "90% used"])
    }

    func testClaudeWindowValueIsThePercentUsed() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.value.value), [12, 40, 90])
    }

    func testClaudeWindowValueUnitIsPercent() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.value.unit), ["%", "%", "%"])
    }

    func testClaudeWindowColorFollowsHowMuchIsUsed() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.value.color), [.green, .green, .red])
    }

    func testClaudeWindowResetTimeIsTheWindowsResetTime() throws {
        XCTAssertEqual(try claudeMeterItems().map(\.resetsAt), [
            now.addingTimeInterval(3 * 3600),
            now.addingTimeInterval(6 * 86400),
            now.addingTimeInterval(6 * 86400),
        ])
    }

    func testFiveHourItemIdIsFiveHourForClaudeOpenCodeGoAndACodexSeat() throws {
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex]),
            answer: answer([
                claudeLogin(fiveHour: 0.12),
                login(
                    provider: "opencode-go", id: "opencode-go", piLogins: ["opencode-go"],
                    windows: [
                        window("five_hour", fraction: 0.04),
                        window("weekly", fraction: 0.18),
                        window("monthly", fraction: 0.72),
                    ]),
                codexLogin(email: "a-seat@example.com", login: "codex-a"),
            ])
        )

        let meters = metersSections(built.snapshot)
        let itemIDsBySection: [String: [String]] = Dictionary(
            uniqueKeysWithValues: meters.map { ($0.id ?? "", $0.items.map(\.id)) }
        )
        XCTAssertEqual(itemIDsBySection["claude"], ["five_hour"])
        XCTAssertEqual(itemIDsBySection["opencode-go"], ["five_hour", "weekly", "monthly"])
        XCTAssertEqual(itemIDsBySection["codex:codex-a"], ["five_hour", "weekly"])
    }

    func testPiProvidersNameThePiLoginsEachAccountCovers() throws {
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex, .openRouter]),
            answer: answer([
                claudeLogin(fiveHour: 0.12),
                login(provider: "opencode-go", id: "opencode-go", piLogins: ["opencode-go"], windows: []),
                openRouterLogin("openrouter", totalCredits: 20, totalUsage: 3.37),
                codexLogin(email: "a-seat@example.com", login: "codex-a"),
            ])
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["claude"]?["piProviders"] as? [String], ["anthropic", "claude-bridge"])
        XCTAssertEqual(sections["opencode-go"]?["piProviders"] as? [String], ["opencode-go"])
        XCTAssertEqual(sections["codex:codex-a"]?["piProviders"] as? [String], ["codex-a"])
        XCTAssertEqual(sections["openrouter"]?["piProviders"] as? [String], ["openrouter"])
    }

    // MARK: - Missing sign-ins, failures, resumable details

    func testMissingOrExpiredSignInHasNoSection() {
        // No Claude, OpenCode Go or OpenRouter login is in the answer at
        // all, and the one Codex login reads as signed out with no
        // numbers: none of them has a card.
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex, .openRouter]),
            answer: answer([
                codexLogin(email: "gone-seat@example.com", login: "codex-gone", windows: [], state: "signed-out")
            ])
        )

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testAFailedCheckIsARedNoticeWithTheReadersReason() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: answer([claudeLogin(state: "failed", reason: "Claude usage returned HTTP 500", windows: [])])
        )

        let notice = try XCTUnwrap(
            noticeSections(built.snapshot).first, "expected a notice section"
        )
        XCTAssertEqual(notice.id, "claude")
        XCTAssertEqual(notice.title, "Claude")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "Claude usage returned HTTP 500")
    }

    func testBankedResetsFollowTheCodexMetersAsTheirOwnSection() {
        let built = bankedResetsSnapshot()

        XCTAssertEqual(built.snapshot.sections.map(\.kind), [.meters, .figures])
    }

    func testBankedResetNamesAreTheResetTitles() throws {
        let figures = try bankedResetFigures()

        XCTAssertEqual(figures.items.map(\.name), ["Full reset (Weekly + 5 hr)", "Full reset (Weekly + 5 hr)"])
    }

    func testBankedResetValueUntilIsTheExpiryDate() throws {
        let figures = try bankedResetFigures()

        XCTAssertEqual(figures.items.map(\.value.until), [
            now.addingTimeInterval(3 * 3600),
            now.addingTimeInterval(10 * 86400),
        ])
    }

    func testBankedResetIsOrangeWithinTwoDaysOfExpiring() throws {
        let figures = try bankedResetFigures()

        XCTAssertEqual(figures.items.map(\.value.color), [.orange, nil])
    }

    func testBankedResetCountsDownToItsExpiry() throws {
        let figures = try bankedResetFigures()

        XCTAssertEqual(figures.items.first?.value.text, "in 3h0m")
    }

    func testSubscriptionNoteSurvivesDecodeAsAnOrangeNoticeRightAfterTheMeters() throws {
        let built = build(
            config: makeConfig(providers: [.codex]),
            answer: answer([
                codexLogin(
                    email: "a-seat@example.com", login: "codex-a",
                    note: "Your workspace is out of credits. Add credits to continue using Codex.")
            ])
        )

        // Read back through bar-kit's own decoder, so a note written where
        // that decoder cannot carry it fails here instead of vanishing.
        let decoded = try Snapshot.decode(try built.encodedData())
        guard decoded.sections.count == 2 else {
            return XCTFail("expected meters and a notice, got \(decoded.sections.count) sections")
        }
        guard case .meters(let meters) = decoded.sections[0] else {
            return XCTFail("expected the seat's meters first, got \(decoded.sections[0].kind)")
        }
        XCTAssertEqual(meters.id, "codex:codex-a")
        guard case .notice(let notice) = decoded.sections[1] else {
            return XCTFail("expected a notice right after the meters, got \(decoded.sections[1].kind)")
        }
        XCTAssertEqual(notice.id, "codex:codex-a-note")
        XCTAssertEqual(
            notice.text,
            "Your workspace is out of credits. Add credits to continue using Codex."
        )
        XCTAssertEqual(notice.color, .orange)
        XCTAssertNil(notice.title)
        XCTAssertNil(notice.subtitle)
    }

    func testSubscriptionNoteIsStillShownForASeatWithNoWindows() throws {
        let built = build(
            config: makeConfig(providers: [.codex]),
            answer: answer([
                codexLogin(
                    email: "a-seat@example.com", login: "codex-a", windows: [],
                    note: "Your workspace is out of credits. Add credits to continue using Codex.")
            ])
        )

        let decoded = try Snapshot.decode(try built.encodedData())
        let notices = decoded.sections.compactMap { section -> NoticeSection? in
            if case .notice(let notice) = section { return notice }
            return nil
        }
        XCTAssertEqual(notices.map(\.text), [
            "Your workspace is out of credits. Add credits to continue using Codex.",
            "No rate-limit windows reported.",
        ])
        XCTAssertEqual(notices.map(\.color), [.orange, .gray])
    }

    func testSignedInAccountWithNoWindowsShowsNoRateLimitWindowsReported() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: answer([claudeLogin(windows: [])])
        )

        let decoded = try Snapshot.decode(try built.encodedData())
        guard decoded.sections.count == 2 else {
            return XCTFail("expected meters and a notice, got \(decoded.sections.count) sections")
        }
        guard case .meters(let meters) = decoded.sections[0] else {
            return XCTFail("expected the account's meters first, got \(decoded.sections[0].kind)")
        }
        XCTAssertEqual(meters.id, "claude")
        XCTAssertTrue(meters.items.isEmpty)
        guard case .notice(let notice) = decoded.sections[1] else {
            return XCTFail("expected a notice after the empty meters, got \(decoded.sections[1].kind)")
        }
        XCTAssertEqual(notice.text, "No rate-limit windows reported.")
        XCTAssertEqual(notice.color, .gray)
        XCTAssertNil(notice.title)
        XCTAssertNil(notice.subtitle)
    }

    func testOpenRouterBalanceMeterShowsDollarsLeftAndNoReset() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer([openRouterLogin("openrouter", totalCredits: 20, totalUsage: 3.37)])
        )

        let section = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(section.id, "openrouter")
        XCTAssertEqual(section.title, "OpenRouter")
        XCTAssertEqual(section.subtitle, "credits")
        let item = try XCTUnwrap(section.items.first)
        XCTAssertEqual(item.id, "balance")
        XCTAssertEqual(item.name, "Balance")
        XCTAssertEqual(item.fraction ?? -1, 3.37 / 20, accuracy: 1e-9)
        XCTAssertEqual(item.value.text, "$16.63 left of $20.00")
        XCTAssertEqual(item.value.value ?? -1, 16.63, accuracy: 1e-9)
        XCTAssertNil(item.resetsAt)
    }

    func testTwoOpenRouterLoginsAreTwoCreditSectionsNamedForTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer(twoOpenRouterLogins)
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["openrouter", "orfree"])
    }

    func testTwoOpenRouterLoginsAreTitledWithTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer(twoOpenRouterLogins)
        )

        XCTAssertEqual(
            metersSections(built.snapshot).map(\.title),
            ["OpenRouter (openrouter)", "OpenRouter (orfree)"]
        )
    }

    func testTwoOpenRouterLoginsNameTheirPiLoginsAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer(twoOpenRouterLogins)
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["openrouter"]?["piProviders"] as? [String], ["openrouter"])
        XCTAssertEqual(sections["orfree"]?["piProviders"] as? [String], ["orfree"])
    }

    func testASignedOutOpenRouterLoginShowsNoCardWhileTheOtherShows() throws {
        // The reader calls the first login signed out and it kept no
        // balance with a reset ahead, so it has no card; the other shows.
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer([
                openRouterLogin("openrouter", state: "signed-out"),
                openRouterLogin("orfree", totalCredits: 20, totalUsage: 4),
            ])
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["orfree"])
    }

    func testASignedOutLoginDoesNotCountForTheTitleRule() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: answer([
                openRouterLogin("openrouter", state: "signed-out"),
                openRouterLogin("orfree", totalCredits: 20, totalUsage: 4),
            ])
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.title), ["OpenRouter"])
    }

    func testTheLabelReadsTheFirstShowingOpenRouterLoginInCardOrder() {
        let built = build(
            config: makeConfig(providers: [.openRouter], menuBar: .openRouter),
            answer: answer([
                openRouterLogin("openrouter", totalCredits: 20, totalUsage: 10),
                openRouterLogin("orfree", totalCredits: 20, totalUsage: 4),
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "50%")
    }

    func testTheLabelSkipsASignedOutOpenRouterLogin() {
        let built = build(
            config: makeConfig(providers: [.openRouter], menuBar: .openRouter),
            answer: answer([
                openRouterLogin("openrouter", state: "signed-out"),
                openRouterLogin("orfree", totalCredits: 20, totalUsage: 4),
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "20%")
    }

    func testLinksSectionComesLast() throws {
        let config = makeConfig(
            providers: [.claude],
            links: [
                Config.Link(title: "OpenAI usage", url: URL(string: "https://platform.openai.com/usage")!),
                Config.Link(title: "OpenAI status", url: URL(string: "https://status.openai.com")!),
            ]
        )
        let built = build(
            config: config,
            answer: answer([claudeLogin(fiveHour: 0.12)])
        )

        let last = try XCTUnwrap(built.snapshot.sections.last)
        guard case .links(let links) = last else {
            return XCTFail("expected the links section last, got \(last.kind)")
        }
        XCTAssertEqual(links.items.map(\.title), ["OpenAI usage", "OpenAI status"])
        XCTAssertEqual(
            links.items.map(\.url),
            [URL(string: "https://platform.openai.com/usage")!, URL(string: "https://status.openai.com")!]
        )
    }

    // MARK: - Token Harbor

    func testATokenHarborLoginIsAMetersSectionNamedForItsPiLogin() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer([tokenHarborLogin("tokenharbor")])
        )

        let section = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(section.id, "tokenharbor")
        XCTAssertEqual(section.title, "Token Harbor")
        XCTAssertEqual(section.subtitle, "Agent Pass")
    }

    func testATokenHarborLoginNamesItsPiLoginAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer([tokenHarborLogin("tokenharbor")])
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["tokenharbor"]?["piProviders"] as? [String], ["tokenharbor"])
    }

    func testATokenHarborLoginHasOneWeeklyItemResettingAtItsResetTime() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer([tokenHarborLogin("tokenharbor")])
        )

        let item = try XCTUnwrap(try XCTUnwrap(metersSections(built.snapshot).first).items.first)
        XCTAssertEqual(item.id, "weekly")
        XCTAssertEqual(item.resetsAt, now.addingTimeInterval(6 * 86400))
    }

    func testASignedOutTokenHarborKeyShowsNoSection() {
        // The reader calls the login signed out with no window whose
        // reset is ahead, so it has no card.
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer([tokenHarborLogin("tokenharbor", state: "signed-out", windows: [])])
        )

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testNoTokenHarborLoginShowsNoSection() {
        let built = build(config: makeConfig(providers: [.tokenHarbor]), answer: emptyAnswer())

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testTwoTokenHarborLoginsAreTwoSectionsNamedForTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer(twoTokenHarborLogins)
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["harbor-two", "tokenharbor"])
    }

    func testTwoTokenHarborLoginsAreTitledWithTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer(twoTokenHarborLogins)
        )

        XCTAssertEqual(
            metersSections(built.snapshot).map(\.title),
            ["Token Harbor (harbor-two)", "Token Harbor (tokenharbor)"]
        )
    }

    func testTwoTokenHarborLoginsNameTheirPiLoginsAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer(twoTokenHarborLogins)
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["harbor-two"]?["piProviders"] as? [String], ["harbor-two"])
        XCTAssertEqual(sections["tokenharbor"]?["piProviders"] as? [String], ["tokenharbor"])
    }

    func testTwoTokenHarborLoginsEachHaveOneWeeklyItem() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer(twoTokenHarborLogins)
        )

        XCTAssertEqual(metersSections(built.snapshot).map { $0.items.map(\.id) }, [["weekly"], ["weekly"]])
    }

    func testASignedOutTokenHarborLoginDoesNotCountForTheTitleRule() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            answer: answer([
                tokenHarborLogin("harbor-two", state: "signed-out", windows: []),
                tokenHarborLogin("tokenharbor"),
            ])
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.title), ["Token Harbor"])
    }

    // MARK: - How old a card's numbers are, and signed-out logins

    func testCardWhoseNewestNumberIsTwoMinutesOldAtTheDefaultIntervalShowsNoAge() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: PiChainsAnswer(checkedAt: now, logins: [claudeLogin(newestCheckedAt: now.addingTimeInterval(-120))])
        )

        let claude = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(claude.subtitle, "Max")
    }

    func testCardWhoseNewestNumberIsEightMinutesOldAtTheDefaultIntervalShows8mOldAfterItsSubtitle() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: PiChainsAnswer(checkedAt: now, logins: [claudeLogin(newestCheckedAt: now.addingTimeInterval(-480))])
        )

        let claude = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(claude.subtitle, "Max \u{00B7} 8m old")
    }

    func testCardWhoseNewestNumberIsSixtyFourMinutesOldAtTheDefaultIntervalShows1h4mOld() throws {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: PiChainsAnswer(checkedAt: now, logins: [claudeLogin(newestCheckedAt: now.addingTimeInterval(-3840))])
        )

        let claude = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(claude.subtitle, "Max \u{00B7} 1h4m old")
    }

    func testCardWhoseNewestNumberIsEightMinutesOldAtA600SecondIntervalShowsNoAge() throws {
        let built = build(
            config: makeConfig(providers: [.claude], refreshSeconds: 600),
            answer: PiChainsAnswer(checkedAt: now, logins: [claudeLogin(newestCheckedAt: now.addingTimeInterval(-480))])
        )

        let claude = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(claude.subtitle, "Max")
    }

    func testCardWhoseNewestNumberIsThirteenMinutesOldAtA600SecondIntervalShows13mOld() throws {
        let built = build(
            config: makeConfig(providers: [.claude], refreshSeconds: 600),
            answer: PiChainsAnswer(checkedAt: now, logins: [claudeLogin(newestCheckedAt: now.addingTimeInterval(-780))])
        )

        let claude = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(claude.subtitle, "Max \u{00B7} 13m old")
    }

    func testOpenCodeGoCardWithNoSubtitleAndEightMinuteOldNewestNumberShows8mOldAlone() throws {
        let login = PiChainsAnswer.Login(
            id: "opencode-go", provider: "opencode-go", piLogins: ["opencode-go"],
            plan: nil, accountName: nil,
            windows: [
                window("five_hour", fraction: 0.04, resetsAt: now.addingTimeInterval(90 * 60), checkedAt: now.addingTimeInterval(-480)),
                window("weekly", fraction: 0.18, resetsAt: now.addingTimeInterval(4 * 86400), checkedAt: now.addingTimeInterval(-5400)),
            ],
            balance: nil,
            check: PiChainsAnswer.Check(state: "good", checkedAt: now.addingTimeInterval(-480), reason: nil))
        let built = build(
            config: makeConfig(providers: [.openCodeGo]),
            answer: PiChainsAnswer(checkedAt: now, logins: [login])
        )

        let go = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(go.subtitle, "8m old")
    }

    func testSignedOutGeminiWhoseWeeklyWindowResetsTomorrowKeepsItsCardWithItsLastNumberAndAge() throws {
        let login = signedOutGeminiLogin()
        let built = build(
            config: makeConfig(providers: [.gemini]),
            answer: PiChainsAnswer(checkedAt: now, logins: [login])
        )

        let gemini = try XCTUnwrap(metersSections(built.snapshot).first { $0.id == "gemini" })
        XCTAssertEqual(gemini.subtitle, "8m old")
        XCTAssertEqual(gemini.items.map(\.value.text), ["22% used", "47% used"])
    }

    func testSignedOutGeminiWhoseWindowsHaveAllResetHasNoCard() {
        let login = signedOutGeminiLogin()
        let afterAllResets = now.addingTimeInterval(86400 + 60)
        let built = build(
            config: makeConfig(providers: [.gemini]),
            answer: PiChainsAnswer(checkedAt: afterAllResets, logins: [login]),
            now: afterAllResets
        )

        XCTAssertTrue(metersSections(built.snapshot).isEmpty)
    }

    func testSignedOutOpenRouterWithAKeptBalanceHasNoCard() {
        let login = PiChainsAnswer.Login(
            id: "openrouter:openrouter", provider: "openrouter", piLogins: ["openrouter"],
            plan: nil, accountName: nil, windows: [],
            balance: PiChainsAnswer.Balance(
                remaining: 5, totalCredits: 20, totalUsage: 15,
                checkedAt: now.addingTimeInterval(-480)),
            check: PiChainsAnswer.Check(state: "signed-out", checkedAt: now, reason: "no key"))
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            answer: PiChainsAnswer(checkedAt: now, logins: [login])
        )

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    // MARK: - Encoding contract

    func testEncodedSnapshotDecodesWithBarKitTypes() throws {
        let built = build(
            config: makeConfig(providers: [.claude, .codex]),
            answer: answer([
                claudeLogin(fiveHour: 0.12, weekly: 0.40),
                codexLogin(email: "a-seat@example.com", login: "codex-a"),
            ])
        )

        let decoded = try Snapshot.decode(try built.encodedData())
        XCTAssertEqual(decoded, built.snapshot)
    }

    // MARK: - Fixtures

    /// A Claude account with three windows, the first two resetting at the
    /// times the tests expect, as the Claude meters section builds them.
    private func claudeMeterItems() throws -> [MeterItem] {
        let built = build(
            config: makeConfig(providers: [.claude]),
            answer: answer([
                claudeLogin(windows: [
                    window("five_hour", fraction: 0.12, resetsAt: now.addingTimeInterval(3 * 3600)),
                    window("weekly", fraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400)),
                    window("seven_day_opus", fraction: 0.90, resetsAt: now.addingTimeInterval(6 * 86400)),
                ])
            ])
        )
        return try XCTUnwrap(metersSections(built.snapshot).first).items
    }

    /// A Codex seat with two banked resets, one expiring in three hours and
    /// one in ten days.
    private func bankedResetsSnapshot() -> UsageSnapshot {
        build(
            config: makeConfig(providers: [.codex]),
            answer: answer([
                codexLogin(
                    email: "a-seat@example.com", login: "codex-a",
                    resetCredits: [
                        ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(3 * 3600)),
                        ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(10 * 86400)),
                    ])
            ]))
    }

    /// The figures section holding the banked resets, after the Codex meters.
    private func bankedResetFigures() throws -> FiguresSection {
        let figures = bankedResetsSnapshot().snapshot.sections.compactMap { section -> FiguresSection? in
            if case .figures(let figures) = section { return figures }
            return nil
        }
        return try XCTUnwrap(figures.first, "a figures section follows the Codex meters")
    }

    private func build(config: Config, answer: PiChainsAnswer, now: Date? = nil) -> UsageSnapshot {
        SnapshotBuilder.build(config: config, answer: answer, readerError: nil, now: now ?? self.now)
    }

    private func emptyAnswer() -> PiChainsAnswer {
        PiChainsAnswer(checkedAt: now, logins: [])
    }

    private func answer(_ logins: [PiChainsAnswer.Login]) -> PiChainsAnswer {
        PiChainsAnswer(checkedAt: now, logins: logins)
    }

    /// One login in a reader answer, good unless `state` says otherwise.
    private func login(
        provider: String, id: String, piLogins: [String],
        plan: String? = nil, accountName: String? = nil,
        windows: [PiChainsAnswer.Window], balance: PiChainsAnswer.Balance? = nil,
        state: String = "good", reason: String? = nil,
        resetCredits: [ResetCredit] = [], note: String? = nil
    ) -> PiChainsAnswer.Login {
        PiChainsAnswer.Login(
            id: id, provider: provider, piLogins: piLogins,
            plan: plan, accountName: accountName,
            windows: windows, balance: balance,
            check: PiChainsAnswer.Check(state: state, checkedAt: now, reason: reason),
            resetCredits: resetCredits, note: note)
    }

    private func window(
        _ id: String, fraction: Double, resetsAt: Date? = nil, checkedAt: Date? = nil
    ) -> PiChainsAnswer.Window {
        PiChainsAnswer.Window(id: id, usedFraction: fraction, resetsAt: resetsAt, checkedAt: checkedAt)
    }

    /// A Claude login with the given windows present, at the given
    /// fractions; a nil fraction leaves its window out.
    private func claudeLogin(fiveHour: Double? = nil, weekly: Double? = nil) -> PiChainsAnswer.Login {
        var windows: [PiChainsAnswer.Window] = []
        if let fiveHour {
            windows.append(window("five_hour", fraction: fiveHour))
        }
        if let weekly {
            windows.append(window("weekly", fraction: weekly))
        }
        return claudeLogin(windows: windows)
    }

    private func claudeLogin(
        state: String = "good", reason: String? = nil, windows: [PiChainsAnswer.Window]
    ) -> PiChainsAnswer.Login {
        login(
            provider: "claude", id: "claude", piLogins: ["anthropic", "claude-bridge"],
            plan: "max", windows: windows, state: state, reason: reason)
    }

    /// A Codex seat login: its email is the account name the reader
    /// reports, its pi login names the section, and by default it has
    /// the two windows with the fractions the tests expect.
    private func codexLogin(
        email: String, login piLogin: String,
        windows: [PiChainsAnswer.Window] = [
            PiChainsAnswer.Window(id: "five_hour", usedFraction: 0.62, resetsAt: nil, checkedAt: nil),
            PiChainsAnswer.Window(id: "weekly", usedFraction: 0.31, resetsAt: nil, checkedAt: nil),
        ],
        state: String = "good", reason: String? = nil,
        resetCredits: [ResetCredit] = [], note: String? = nil
    ) -> PiChainsAnswer.Login {
        login(
            provider: "codex", id: "codex:\(piLogin)", piLogins: [piLogin],
            accountName: email, windows: windows,
            state: state, reason: reason, resetCredits: resetCredits, note: note)
    }

    /// An OpenRouter login named by its pi login, with a balance when
    /// credits are given and none when they are not.
    private func openRouterLogin(
        _ piLogin: String, totalCredits: Double? = nil, totalUsage: Double? = nil,
        state: String = "good", reason: String? = nil
    ) -> PiChainsAnswer.Login {
        let balance: PiChainsAnswer.Balance?
        if let totalCredits, let totalUsage {
            balance = PiChainsAnswer.Balance(
                remaining: totalCredits - totalUsage, totalCredits: totalCredits,
                totalUsage: totalUsage, checkedAt: nil)
        } else {
            balance = nil
        }
        return login(
            provider: "openrouter", id: "openrouter:\(piLogin)", piLogins: [piLogin],
            windows: [], balance: balance, state: state, reason: reason)
    }

    /// A Token Harbor login named by its pi login, with the Pass's one
    /// weekly window unless other windows are given.
    private func tokenHarborLogin(
        _ piLogin: String, state: String = "good", reason: String? = nil,
        windows: [PiChainsAnswer.Window]? = nil
    ) -> PiChainsAnswer.Login {
        login(
            provider: "tokenharbor", id: "tokenharbor:\(piLogin)", piLogins: [piLogin],
            plan: "Agent Pass",
            windows: windows ?? [window("weekly", fraction: 0.16, resetsAt: now.addingTimeInterval(6 * 86400))],
            state: state, reason: reason)
    }

    /// Two OpenRouter logins with credits, in card order: the established
    /// `openrouter` login and a second `orfree` one.
    private var twoOpenRouterLogins: [PiChainsAnswer.Login] {
        [
            openRouterLogin("openrouter", totalCredits: 20, totalUsage: 3.37),
            openRouterLogin("orfree", totalCredits: 10, totalUsage: 1),
        ]
    }

    /// Two Token Harbor logins with the Pass's answer, in pi-name order.
    private var twoTokenHarborLogins: [PiChainsAnswer.Login] {
        [
            tokenHarborLogin("harbor-two"),
            tokenHarborLogin("tokenharbor"),
        ]
    }

    /// A Claude login whose five-hour number was obtained at
    /// `newestCheckedAt` and whose weekly number is ninety minutes older,
    /// so the age on its card is judged by the newest of the two.
    private func claudeLogin(newestCheckedAt: Date) -> PiChainsAnswer.Login {
        PiChainsAnswer.Login(
            id: "claude", provider: "claude", piLogins: ["anthropic", "claude-bridge"],
            plan: "max", accountName: nil,
            windows: [
                window("five_hour", fraction: 0.12, resetsAt: now.addingTimeInterval(3 * 3600), checkedAt: newestCheckedAt),
                window("weekly", fraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400), checkedAt: now.addingTimeInterval(-5400)),
            ],
            balance: nil,
            check: PiChainsAnswer.Check(state: "good", checkedAt: newestCheckedAt, reason: nil))
    }

    /// A signed-out Gemini login whose numbers were obtained eight minutes
    /// before `now`, whose five-hour window has already reset and whose
    /// weekly window resets a day after `now`.
    private func signedOutGeminiLogin() -> PiChainsAnswer.Login {
        PiChainsAnswer.Login(
            id: "gemini", provider: "gemini", piLogins: ["antigravity"],
            plan: nil, accountName: nil,
            windows: [
                window("five_hour", fraction: 0.22, resetsAt: now.addingTimeInterval(-3600), checkedAt: now.addingTimeInterval(-480)),
                window("weekly", fraction: 0.47, resetsAt: now.addingTimeInterval(86400), checkedAt: now.addingTimeInterval(-480)),
            ],
            balance: nil,
            check: PiChainsAnswer.Check(state: "signed-out", checkedAt: now, reason: "not signed in"))
    }

    private func makeConfig(
        providers: [Config.Provider], hidden: [Config.Provider] = [],
        refreshSeconds: Int = 60,
        menuBar: Config.Provider = .claude, links: [Config.Link] = []
    ) -> Config {
        Config(
            providers: providers, hidden: hidden, menuBar: menuBar,
            piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
            refreshSeconds: refreshSeconds, links: links
        )
    }

    /// The notice sections of a Snapshot, in the order they appear.
    private func noticeSections(_ snapshot: Snapshot) -> [NoticeSection] {
        snapshot.sections.compactMap { section -> NoticeSection? in
            if case .notice(let notice) = section { return notice }
            return nil
        }
    }

    private func metersSections(_ snapshot: Snapshot) -> [MetersSection] {
        snapshot.sections.compactMap { section -> MetersSection? in
            guard case .meters(let meters) = section else { return nil }
            return meters
        }
    }

    /// The encoded sections by id, as a reader that knows usage-bar's own
    /// field (`piProviders`) reads them.
    private func encodedSections(_ built: UsageSnapshot) throws -> [String: [String: Any]] {
        let data = try built.encodedData()
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let sections = try XCTUnwrap(root["sections"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: sections.compactMap { section in
            (section["id"] as? String).map { ($0, section) }
        })
    }
}
