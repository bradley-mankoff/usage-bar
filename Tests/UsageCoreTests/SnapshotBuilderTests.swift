import XCTest
import Foundation
import BarSnapshot
@testable import UsageCore

/// The Snapshot builder seam: fixed results and a fixed clock in, one Bar
/// Snapshot out, exactly as the Epic's Spec gives the Snapshot contents.
final class SnapshotBuilderTests: XCTestCase {
    private let now = SnapshotBuilderTests.fixedNow

    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-13T18:00:00Z")!

    // MARK: - Headers and label

    func testSnapshotSchemaIsBarSnapshotVersionOne() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), poll: emptyPoll())

        XCTAssertEqual(built.snapshot.schema, "bar-snapshot/1")
    }

    func testSnapshotSourceIsUsageBar() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), poll: emptyPoll())

        XCTAssertEqual(built.snapshot.source, "usage-bar")
    }

    func testSnapshotTitleIsUsage() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), poll: emptyPoll())

        XCTAssertEqual(built.snapshot.title, "Usage")
    }

    func testSnapshotGeneratedAtIsTheTimeItWasBuilt() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), poll: emptyPoll())

        XCTAssertEqual(built.snapshot.generatedAt, now)
    }

    func testSnapshotRefreshSecondsIsTheConfiguredInterval() {
        let built = build(config: makeConfig(providers: [.claude], refreshSeconds: 60), poll: emptyPoll())

        XCTAssertEqual(built.snapshot.refreshSeconds, 60)
    }

    func testLabelEqualsTheMenuBarLabelTodayAndCarriesTheWorseWindowColor() throws {
        let claude = claudeUsage(fiveHour: 0.12, weekly: 0.85)
        let built = build(
            config: makeConfig(providers: [.claude]),
            poll: Poll(claude: .success(claude), openCodeGo: nil, codexSeats: [])
        )

        XCTAssertEqual(built.snapshot.label.text, "12% \u{00B7} 85%")
        XCTAssertEqual(built.snapshot.label.color, .red)
    }

    func testLabelShowsQuestionMarkWhenTheLabelProviderIsHidden() {
        // The label's provider is hidden, but the held Claude result is
        // still in the poll: the label must not read windows from a
        // hidden provider, so it shows "?" as the README says.
        let claude = claudeUsage(fiveHour: 0.12, weekly: 0.40)
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo], hidden: [.claude], menuBar: .claude),
            poll: Poll(claude: .success(claude), openCodeGo: nil, codexSeats: [])
        )

        XCTAssertEqual(built.snapshot.label.text, "?")
        XCTAssertNil(built.snapshot.label.color)
    }

    func testLabelIsGreenWhenBothMenuBarWindowsAreGreen() {
        let claude = claudeUsage(fiveHour: 0.12, weekly: 0.40)
        let built = build(
            config: makeConfig(providers: [.claude]),
            poll: Poll(claude: .success(claude), openCodeGo: nil, codexSeats: [])
        )

        XCTAssertEqual(built.snapshot.label.text, "12% \u{00B7} 40%")
        XCTAssertEqual(built.snapshot.label.color, .green)
    }

    // MARK: - Sections in config order

    func testEverySignedInAccountIsAMetersSectionInConfigOrderWithStableIds() throws {
        let poll = Poll(
            claude: .success(claudeUsage(fiveHour: 0.12, weekly: 0.40)),
            openCodeGo: .success(SubscriptionUsage(
                name: "OpenCode Go", plan: nil,
                windows: [UsageWindow(id: "rolling", label: "5 Hour", usedFraction: 0.04, resetsAt: nil)]
            )),
            openRouter: [LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37)))],
            codexSeats: [
                SeatPoll(email: "b-seat@example.com", login: "codex-b", result: .success(codexUsage(email: "b-seat@example.com"))),
                SeatPoll(email: "a-seat@example.com", login: "openai-codex", result: .success(codexUsage(email: "a-seat@example.com"))),
            ]
        )
        let built = build(
            config: makeConfig(providers: [.openRouter, .codex, .openCodeGo, .claude]),
            poll: poll
        )

        let meters = metersSections(built.snapshot)
        XCTAssertEqual(meters.map(\.id), ["openrouter", "codex:openai-codex", "codex:codex-b", "opencode-go", "claude"])
        XCTAssertEqual(meters.map(\.title), ["OpenRouter", "Codex", "Codex", "OpenCode Go", "Claude"])
        XCTAssertEqual(meters.map(\.subtitle), ["credits", "a-seat@example.com", "b-seat@example.com", nil, "Max"])
    }

    func testClaudeWindowIdsAreTheWindowKeysWithSevenDayShownAsWeekly() throws {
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
        let poll = Poll(
            claude: .success(claudeUsage(fiveHour: 0.12)),
            openCodeGo: .success(SubscriptionUsage(
                name: "OpenCode Go", plan: nil,
                windows: [
                    UsageWindow(id: "rolling", label: "5 Hour", usedFraction: 0.04, resetsAt: nil),
                    UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.18, resetsAt: nil),
                    UsageWindow(id: "monthly", label: "Monthly", usedFraction: 0.72, resetsAt: nil),
                ]
            )),
            codexSeats: [
                SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(codexUsage(email: "a-seat@example.com"))),
            ]
        )
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex]),
            poll: poll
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
        let poll = Poll(
            claude: .success(claudeUsage(fiveHour: 0.12)),
            openCodeGo: .success(SubscriptionUsage(name: "OpenCode Go", plan: nil, windows: [])),
            openRouter: [LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37)))],
            codexSeats: [
                SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(codexUsage(email: "a-seat@example.com"))),
            ]
        )
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex, .openRouter]),
            poll: poll
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["claude"]?["piProviders"] as? [String], ["anthropic", "claude-bridge"])
        XCTAssertEqual(sections["opencode-go"]?["piProviders"] as? [String], ["opencode-go"])
        XCTAssertEqual(sections["codex:codex-a"]?["piProviders"] as? [String], ["codex-a"])
        XCTAssertEqual(sections["openrouter"]?["piProviders"] as? [String], ["openrouter"])
    }

    // MARK: - Missing sign-ins, failures, resumable details

    func testMissingOrExpiredSignInHasNoSection() {
        let poll = Poll(
            claude: nil,
            openCodeGo: nil,
            codexSeats: [
                SeatPoll(email: "gone-seat@example.com", login: "codex-gone", result: nil),
            ]
        )
        let built = build(
            config: makeConfig(providers: [.claude, .openCodeGo, .codex, .openRouter]),
            poll: poll
        )

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testAnotherFailureIsARedNoticeNamingTheAccountAndThePlainError() throws {
        let poll = Poll(
            claude: .failure(UsageError.http(500, "Claude usage")),
            openCodeGo: nil, codexSeats: []
        )
        let built = build(config: makeConfig(providers: [.claude]), poll: poll)

        let notice = try XCTUnwrap(
            noticeSections(built.snapshot).first, "expected a notice section"
        )
        XCTAssertEqual(notice.id, "claude")
        XCTAssertEqual(notice.title, "Claude")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "Claude usage returned HTTP 500")
    }

    func testClaudeFirstFailureAfterStartupIsARedNoticeInTheSnapshotNotAMissingSection() throws {
        let kept = Claude.keepingLastGood(
            nil, after: .failure(UsageError.http(429, "Claude usage"))
        )
        let built = build(config: makeConfig(providers: [.claude]), poll: Poll(claude: kept))

        let notice = try XCTUnwrap(
            noticeSections(built.snapshot).first, "expected a notice section"
        )
        XCTAssertEqual(notice.id, "claude")
        XCTAssertEqual(notice.title, "Claude")
        XCTAssertEqual(notice.color, .red)
        XCTAssertEqual(notice.text, "Claude usage returned HTTP 429")
    }

    func testClaudeWithNoPreviousResultAndNoPollHasNoSectionInTheSnapshot() {
        let kept = Claude.keepingLastGood(nil, after: nil)
        let built = build(config: makeConfig(providers: [.claude]), poll: Poll(claude: kept))

        XCTAssertTrue(built.snapshot.sections.isEmpty)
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
        var codex = codexUsage(email: "a-seat@example.com")
        codex.note = "Your workspace is out of credits. Add credits to continue using Codex."
        let poll = Poll(
            claude: nil, openCodeGo: nil,
            codexSeats: [SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(codex))]
        )
        let built = build(config: makeConfig(providers: [.codex]), poll: poll)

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
        var codex = SubscriptionUsage(name: "Codex", plan: "a-seat@example.com", windows: [])
        codex.note = "Your workspace is out of credits. Add credits to continue using Codex."
        let poll = Poll(
            claude: nil, openCodeGo: nil,
            codexSeats: [SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(codex))]
        )
        let built = build(config: makeConfig(providers: [.codex]), poll: poll)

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
        let poll = Poll(
            claude: .success(SubscriptionUsage(name: "Claude", plan: "Max", windows: [])),
            openCodeGo: nil, codexSeats: []
        )
        let built = build(config: makeConfig(providers: [.claude]), poll: poll)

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
        let poll = Poll(
            claude: nil, openCodeGo: nil,
            openRouter: [LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37)))],
            codexSeats: []
        )
        let built = build(config: makeConfig(providers: [.openRouter]), poll: poll)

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
            poll: twoOpenRouterLogins
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["openrouter", "orfree"])
    }

    func testTwoOpenRouterLoginsAreTitledWithTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            poll: twoOpenRouterLogins
        )

        XCTAssertEqual(
            metersSections(built.snapshot).map(\.title),
            ["OpenRouter (openrouter)", "OpenRouter (orfree)"]
        )
    }

    func testTwoOpenRouterLoginsNameTheirPiLoginsAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            poll: twoOpenRouterLogins
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["openrouter"]?["piProviders"] as? [String], ["openrouter"])
        XCTAssertEqual(sections["orfree"]?["piProviders"] as? [String], ["orfree"])
    }

    func testARefusedOpenRouterLoginShowsNoCardWhileTheOtherShows() throws {
        // A refused key arrives as a nil result: `Poller.capture` hides
        // HTTP 401 and 403 for every login.
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            poll: Poll(openRouter: [
                LoginPoll(login: "openrouter", result: nil),
                LoginPoll(login: "orfree", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 4))),
            ])
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["orfree"])
    }

    func testARefusedLoginDoesNotCountForTheTitleRule() throws {
        let built = build(
            config: makeConfig(providers: [.openRouter]),
            poll: Poll(openRouter: [
                LoginPoll(login: "openrouter", result: nil),
                LoginPoll(login: "orfree", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 4))),
            ])
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.title), ["OpenRouter"])
    }

    func testTheLabelReadsTheFirstShowingOpenRouterLoginInCardOrder() {
        let built = build(
            config: makeConfig(providers: [.openRouter], menuBar: .openRouter),
            poll: Poll(openRouter: [
                LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 10))),
                LoginPoll(login: "orfree", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 4))),
            ])
        )

        XCTAssertEqual(built.snapshot.label.text, "50%")
    }

    func testTheLabelSkipsARefusedOpenRouterLogin() {
        let built = build(
            config: makeConfig(providers: [.openRouter], menuBar: .openRouter),
            poll: Poll(openRouter: [
                LoginPoll(login: "openrouter", result: nil),
                LoginPoll(login: "orfree", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 4))),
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
        let poll = Poll(
            claude: .success(claudeUsage(fiveHour: 0.12)),
            openCodeGo: nil, codexSeats: []
        )
        let built = build(config: config, poll: poll)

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
            poll: Poll(tokenHarbor: [LoginPoll(login: "tokenharbor", result: .success(tokenHarborUsage()))])
        )

        let section = try XCTUnwrap(metersSections(built.snapshot).first)
        XCTAssertEqual(section.id, "tokenharbor")
        XCTAssertEqual(section.title, "Token Harbor")
        XCTAssertEqual(section.subtitle, "Agent Pass")
    }

    func testATokenHarborLoginNamesItsPiLoginAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: Poll(tokenHarbor: [LoginPoll(login: "tokenharbor", result: .success(tokenHarborUsage()))])
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["tokenharbor"]?["piProviders"] as? [String], ["tokenharbor"])
    }

    func testATokenHarborLoginHasOneWeeklyItemResettingAtItsResetTime() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: Poll(tokenHarbor: [LoginPoll(login: "tokenharbor", result: .success(tokenHarborUsage()))])
        )

        let item = try XCTUnwrap(try XCTUnwrap(metersSections(built.snapshot).first).items.first)
        XCTAssertEqual(item.id, "weekly")
        XCTAssertEqual(item.resetsAt, now.addingTimeInterval(6 * 86400))
    }

    func testARefusedTokenHarborKeyShowsNoSection() {
        // A refused key arrives as a nil result: `Poller.capture` hides
        // HTTP 401 and 403 for every provider.
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: Poll(tokenHarbor: [LoginPoll(login: "tokenharbor", result: nil)])
        )

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testNoTokenHarborLoginShowsNoSection() {
        let built = build(config: makeConfig(providers: [.tokenHarbor]), poll: Poll())

        XCTAssertTrue(built.snapshot.sections.isEmpty)
    }

    func testTwoTokenHarborLoginsAreTwoSectionsNamedForTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: twoTokenHarborLogins
        )

        XCTAssertEqual(metersSections(built.snapshot).map(\.id), ["harbor-two", "tokenharbor"])
    }

    func testTwoTokenHarborLoginsAreTitledWithTheirPiLogins() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: twoTokenHarborLogins
        )

        XCTAssertEqual(
            metersSections(built.snapshot).map(\.title),
            ["Token Harbor (harbor-two)", "Token Harbor (tokenharbor)"]
        )
    }

    func testTwoTokenHarborLoginsNameTheirPiLoginsAsPiProviders() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: twoTokenHarborLogins
        )

        let sections = try encodedSections(built)
        XCTAssertEqual(sections["harbor-two"]?["piProviders"] as? [String], ["harbor-two"])
        XCTAssertEqual(sections["tokenharbor"]?["piProviders"] as? [String], ["tokenharbor"])
    }

    func testTwoTokenHarborLoginsEachHaveOneWeeklyItem() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: twoTokenHarborLogins
        )

        XCTAssertEqual(metersSections(built.snapshot).map { $0.items.map(\.id) }, [["weekly"], ["weekly"]])
    }

    func testARefusedTokenHarborLoginDoesNotCountForTheTitleRule() throws {
        let built = build(
            config: makeConfig(providers: [.tokenHarbor]),
            poll: Poll(tokenHarbor: [
                LoginPoll(login: "harbor-two", result: nil),
                LoginPoll(login: "tokenharbor", result: .success(tokenHarborUsage())),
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

    func testEncodedSnapshotDecodesWithBarKitTypesAndContainsNoTestCredential() throws {
        // The JWT payload carries a-seat@example.com; the token and account
        // id are the secrets a builder given these logins must never print.
        let jwt = "e30.eyJodHRwczovL2FwaS5vcGVuYWkuY29tL3Byb2ZpbGUiOnsiZW1haWwiOiJhLXNlYXRAZXhhbXBsZS5jb20ifX0.sig"
        let auth: [String: [String: Any]] = [
            "codex-a": ["type": "oauth", "access": jwt, "accountId": "acct-secret-123", "expires": 1_900_000_000_000.0],
        ]
        let seat = try XCTUnwrap(Codex.seats(fromPiAuth: auth).first)
        let poll = Poll(
            claude: .success(claudeUsage(fiveHour: 0.12, weekly: 0.40)),
            openCodeGo: nil,
            codexSeats: [SeatPoll(email: seat.email, login: seat.login, result: .success(codexUsage(email: seat.email)))]
        )
        let built = build(config: makeConfig(providers: [.claude, .codex]), poll: poll)

        let data = try built.encodedData()
        let decoded = try Snapshot.decode(data)
        XCTAssertEqual(decoded, built.snapshot)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains(jwt))
        XCTAssertFalse(text.contains("acct-secret-123"))
        XCTAssertFalse(text.contains("sk-ant-secret"))
    }

    // MARK: - Fixtures

    /// A Claude account with three windows, the first two resetting at the
    /// times the tests expect, as the Claude meters section builds them.
    private func claudeMeterItems() throws -> [MeterItem] {
        let claude = SubscriptionUsage(
            name: "Claude", plan: "Max",
            windows: [
                UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.12, resetsAt: now.addingTimeInterval(3 * 3600)),
                UsageWindow(id: "seven_day", label: "Weekly", usedFraction: 0.40, resetsAt: now.addingTimeInterval(6 * 86400)),
                UsageWindow(id: "seven_day_opus", label: "Weekly Opus", usedFraction: 0.90, resetsAt: now.addingTimeInterval(6 * 86400)),
            ]
        )
        let built = build(
            config: makeConfig(providers: [.claude]),
            poll: Poll(claude: .success(claude), openCodeGo: nil, codexSeats: [])
        )
        return try XCTUnwrap(metersSections(built.snapshot).first).items
    }

    /// A Codex seat with two banked resets, one expiring in three hours and
    /// one in ten days.
    private func bankedResetsSnapshot() -> UsageSnapshot {
        var codex = codexUsage(email: "a-seat@example.com")
        codex.resetCredits = [
            ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(3 * 3600)),
            ResetCredit(title: "Full reset (Weekly + 5 hr)", expiresAt: now.addingTimeInterval(10 * 86400)),
        ]
        let poll = Poll(
            claude: nil, openCodeGo: nil,
            codexSeats: [SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(codex))]
        )
        return build(config: makeConfig(providers: [.codex]), poll: poll)
    }

    /// The figures section holding the banked resets, after the Codex meters.
    private func bankedResetFigures() throws -> FiguresSection {
        let figures = bankedResetsSnapshot().snapshot.sections.compactMap { section -> FiguresSection? in
            if case .figures(let figures) = section { return figures }
            return nil
        }
        return try XCTUnwrap(figures.first, "a figures section follows the Codex meters")
    }

    private func build(config: Config, poll: Poll) -> UsageSnapshot {
        SnapshotBuilder.build(config: config, poll: poll, now: now)
    }

    private func build(config: Config, answer: PiChainsAnswer, now: Date? = nil) -> UsageSnapshot {
        SnapshotBuilder.build(config: config, answer: answer, readerError: nil, now: now ?? self.now)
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
            check: PiChainsAnswer.Check(state: "signed-out", checkedAt: now, reason: "agy is not signed in"))
    }

    private func window(
        _ id: String, fraction: Double, resetsAt: Date?, checkedAt: Date
    ) -> PiChainsAnswer.Window {
        PiChainsAnswer.Window(id: id, usedFraction: fraction, resetsAt: resetsAt, checkedAt: checkedAt)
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

    private func emptyPoll() -> Poll {
        Poll(claude: nil, openCodeGo: nil, codexSeats: [])
    }

    private func claudeUsage(fiveHour: Double? = nil, weekly: Double? = nil) -> SubscriptionUsage {
        var windows: [UsageWindow] = []
        if let fiveHour {
            windows.append(UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: fiveHour, resetsAt: nil))
        }
        if let weekly {
            windows.append(UsageWindow(id: "seven_day", label: "Weekly", usedFraction: weekly, resetsAt: nil))
        }
        return SubscriptionUsage(name: "Claude", plan: "Max", windows: windows)
    }

    private func tokenHarborUsage() -> SubscriptionUsage {
        SubscriptionUsage(
            name: "Token Harbor", plan: "Agent Pass",
            windows: [
                UsageWindow(
                    id: "weekly", label: "Weekly", usedFraction: 0.16,
                    resetsAt: now.addingTimeInterval(6 * 86400)),
            ]
        )
    }

    /// Two OpenRouter logins with credits, in card order: the established
    /// `openrouter` login and a second `orfree` one.
    private var twoOpenRouterLogins: Poll {
        Poll(openRouter: [
            LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37))),
            LoginPoll(login: "orfree", result: .success(OpenRouter.Credits(totalCredits: 10, totalUsage: 1))),
        ])
    }

    /// Two Token Harbor logins with the Pass's answer, in pi-name order.
    private var twoTokenHarborLogins: Poll {
        Poll(tokenHarbor: [
            LoginPoll(login: "harbor-two", result: .success(tokenHarborUsage())),
            LoginPoll(login: "tokenharbor", result: .success(tokenHarborUsage())),
        ])
    }

    private func codexUsage(email: String) -> SubscriptionUsage {
        SubscriptionUsage(
            name: "Codex", plan: email,
            windows: [
                UsageWindow(id: "openai-codex:primary_window", label: "5 Hour", usedFraction: 0.62, resetsAt: nil),
                UsageWindow(id: "openai-codex:secondary_window", label: "Weekly", usedFraction: 0.31, resetsAt: nil),
            ]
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

