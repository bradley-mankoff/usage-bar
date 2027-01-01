import Foundation
import BarSnapshot

/// What usage-bar shows, as one Bar Snapshot plus the one field usage-bar
/// adds in its JSON: each meters section's `piProviders` (the pi logins the
/// account covers, which pi-chains reads and renderers ignore). bar-kit's
/// `Snapshot` types carry no such field, and its decoder ignores fields it
/// does not know, so `encodedData()` writes the typed Snapshot and then
/// sets `piProviders` on the meters sections of the JSON it produced. A
/// caller that hands the typed `snapshot` to bar-kit (the app's menu, its
/// Snapshot file writer) simply does not publish them yet; a caller that
/// prints `encodedData()` (the snapshot program) publishes the whole
/// document. Everything else the menu shows, subscription notes included,
/// lives in bar-kit's own types (an orange notice after an account's
/// meters), so it survives `Snapshot.decode` and every renderer draws it.
public struct UsageSnapshot: Sendable {
    public let snapshot: Snapshot
    private let piProvidersBySectionID: [String: [String]]

    init(
        snapshot: Snapshot,
        piProvidersBySectionID: [String: [String]]
    ) {
        self.snapshot = snapshot
        self.piProvidersBySectionID = piProvidersBySectionID
    }

    /// The Snapshot as JSON: bar-kit's pretty-printed, sorted-keys encoding,
    /// with `piProviders` set on each meters section that carries them.
    /// Decodes back through bar-kit's types unchanged.
    public func encodedData() throws -> Data {
        let data = try snapshot.encodedData()
        guard !piProvidersBySectionID.isEmpty,
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var sections = root["sections"] as? [[String: Any]]
        else { return data }

        for index in sections.indices {
            guard sections[index]["kind"] as? String == "meters",
                  let id = sections[index]["id"] as? String,
                  let providers = piProvidersBySectionID[id]
            else { continue }
            sections[index]["piProviders"] = providers
        }
        root["sections"] = sections
        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }
}

/// The Snapshot builder: the one function the app, the snapshot program
/// and the tests call to turn the configuration, the reader's answer (or
/// the reason it could not be asked) and the time into the Snapshot they
/// all show, so the menu, the file and the program cannot drift. The app
/// passes the last decoded answer it holds; the snapshot program passes
/// the one answer it asked for.
///
/// Sections follow the shown providers' order, Codex seats sorted by
/// email, links last, and a reader that could not be asked puts one red
/// `pi-chains` notice first, above whatever cards the held answer still
/// shows. A login the reader calls signed out keeps its card while at
/// least one of its windows still has a reset time ahead, and has no card
/// otherwise; one whose check failed but kept numbers shows them; one
/// whose check failed with none is a red notice with the reader's reason.
/// A showing card whose newest number is older than the refresh interval
/// plus two minutes says how old it is after its subtitle. A login of a
/// provider this bar does not know is skipped, and the other cards go on
/// showing.
/// Muse Code is the exception only to a good check: with no window it
/// has no card, as before, but a failed check with no numbers is a red
/// notice like any other login's.
public enum SnapshotBuilder {
    public static func build(
        config: Config, answer: PiChainsAnswer?, readerError: PiChainsReaderError?, now: Date
    ) -> UsageSnapshot {
        build(config: config, answer: answer, readerError: readerError, now: now, firstFetchDone: true)
    }

    /// The Snapshot drawn from an old poll, as the builder tests that
    /// still build from polls use it. The poll becomes the answer it
    /// would have been, and the same drawing follows.
    public static func build(config: Config, poll: Poll, now: Date) -> UsageSnapshot {
        build(config: config, answer: Self.answer(from: poll), readerError: nil, now: now, firstFetchDone: true)
    }

    /// The Snapshot before the first ask has answered: the same
    /// sections an empty answer builds (the configured links, and no
    /// account yet), but its label is the ellipsis the menu bar showed
    /// from launch until the first ask answered. The app hands this
    /// Snapshot to bar-kit's model when it creates the store, because
    /// bar-kit's label view draws nothing while the model holds no
    /// Snapshot at all — a blank menu bar item cannot be clicked, so
    /// Quit would be unreachable until the first refresh finished.
    public static func buildBeforeFirstPoll(config: Config, now: Date) -> UsageSnapshot {
        build(config: config, answer: nil, readerError: nil, now: now, firstFetchDone: false)
    }

    /// What one login draws under this Bead's rules: its last numbers
    /// when signed out while a window reset is still ahead, and nothing
    /// when signed out otherwise; no card for Muse Code when a good check
    /// reports no window; its numbers when the check is good or failed
    /// with kept numbers; and a failure with the reader's reason when the
    /// check failed with none.
    private enum Draw: Equatable {
        case hidden
        case show
        case failure(String)
    }

    private static func draw(
        login: PiChainsAnswer.Login, provider: Config.Provider, now: Date
    ) -> Draw {
        if login.check.state == "signed-out" {
            // A signed-out login keeps its last numbers only while a
            // limit is still to come: a balance alone (OpenRouter's
            // refused key) or windows with no reset time ahead have no
            // card, because nothing shows the numbers must still hold.
            let resetsAhead = login.windows.contains { window in
                window.resetsAt.map { $0 > now } ?? false
            }
            return resetsAhead ? .show : .hidden
        }
        let hasNumbers = !login.windows.isEmpty || login.balance != nil
        // The Muse Code exception is only for a good check: a null
        // allowance arrives signed-out with no windows (hidden above),
        // while a failed check with no kept numbers falls through to
        // its red notice.
        if provider == .museCode && login.check.state == "good" && !hasNumbers { return .hidden }
        if login.check.state == "good" { return .show }
        return hasNumbers
            ? .show
            : .failure(login.check.reason ?? "pi-chains could not check this login")
    }

    private static func build(
        config: Config, answer: PiChainsAnswer?, readerError: PiChainsReaderError?,
        now: Date, firstFetchDone: Bool
    ) -> UsageSnapshot {
        var sections: [SnapshotSection] = []
        var piProvidersBySectionID: [String: [String]] = [:]
        if let readerError {
            sections.append(.notice(NoticeSection(
                id: "pi-chains", title: readerError.snapshotTitle,
                text: readerError.snapshotText, color: .red
            )))
        }

        // The label's windows come out of the same pass that builds each
        // provider's section. A single-login provider's label is its one
        // login, shown or not; Codex's is its first seat by email; the
        // login-per-name providers' is their first showing login. Title
        // and label windows are the provider's `facts`, the one lookup.
        var labelWindows: [UsageWindow]?
        var labelDecided = false
        func takeLabel(_ windows: [UsageWindow]?, when isLabelProvider: Bool) {
            guard isLabelProvider, !labelDecided else { return }
            labelWindows = windows
            labelDecided = true
        }

        let logins = answer?.logins ?? []
        for provider in config.shownProviders {
            let facts = provider.facts
            let isLabelProvider = provider == config.menuBar
            var providerLogins = logins.filter { $0.provider == provider.rawValue }
            switch provider {
            case .codex:
                providerLogins.sort { seatEmail($0) < seatEmail($1) }
            case .openRouter, .tokenHarbor:
                providerLogins.sort { $0.piLoginName < $1.piLoginName }
            default:
                break
            }
            let showing = providerLogins.filter { draw(login: $0, provider: provider, now: now) != .hidden }.count

            for (index, login) in providerLogins.enumerated() {
                let drawn = draw(login: login, provider: provider, now: now)
                let sectionID = sectionID(provider: provider, login: login)
                let title = cardTitle(provider: provider, providerTitle: facts.title, login: login, showing: showing)

                switch drawn {
                case .hidden:
                    break
                case .failure(let reason):
                    sections.append(.notice(NoticeSection(
                        id: sectionID, title: title,
                        subtitle: fallbackSubtitle(provider: provider, login: login),
                        text: reason, color: .red
                    )))
                case .show where provider == .openRouter:
                    let items = login.balance.map { balance -> [MeterItem] in
                        [MeterItem(
                            id: OpenRouter.balanceWindowID, name: "Balance",
                            fraction: balance.usedFraction,
                            value: SnapshotValue(
                                text: "$\(dollarText(balance.remaining)) left of $\(dollarText(balance.totalCredits))",
                                value: balance.remaining,
                                color: balance.usedFraction.map(color(for:))
                            )
                        )]
                    } ?? []
                    sections.append(.meters(MetersSection(
                        id: sectionID, title: title,
                        subtitle: withAge("credits", ageText(for: login, now: now, refreshSeconds: config.refreshSeconds)),
                        items: items
                    )))
                    piProvidersBySectionID[sectionID] = login.piLogins
                    if items.isEmpty {
                        sections.append(.notice(NoticeSection(
                            id: "\(sectionID)-no-windows",
                            text: "No rate-limit windows reported.", color: .gray
                        )))
                    }
                case .show:
                    sections.append(.meters(MetersSection(
                        id: sectionID, title: title,
                        subtitle: withAge(
                            subtitle(provider: provider, login: login),
                            ageText(for: login, now: now, refreshSeconds: config.refreshSeconds)),
                        items: login.windows.map { window in
                            MeterItem(
                                id: window.id, name: windowLabel(window.id),
                                fraction: window.usedFraction,
                                value: SnapshotValue(
                                    text: "\(percentText(window.usedFraction)) used",
                                    value: window.usedFraction * 100,
                                    unit: "%",
                                    color: color(for: window.usedFraction)
                                ),
                                resetsAt: millisecondDate(window.resetsAt)
                            )
                        }
                    )))
                    piProvidersBySectionID[sectionID] = login.piLogins
                    if let note = login.note {
                        sections.append(.notice(NoticeSection(
                            id: "\(sectionID)-note", text: note, color: .orange
                        )))
                    }
                    if login.windows.isEmpty {
                        sections.append(.notice(NoticeSection(
                            id: "\(sectionID)-no-windows",
                            text: "No rate-limit windows reported.", color: .gray
                        )))
                    }
                    if provider == .codex && !login.resetCredits.isEmpty {
                        sections.append(.figures(resetCreditsSection(
                            id: sectionID, credits: login.resetCredits, now: now)))
                    }
                }

                let candidate: [UsageWindow]? = drawn == .show
                    ? labelWindowsFor(provider: provider, login: login)
                    : nil
                switch provider {
                case .claude, .gemini, .museCode, .codex:
                    if index == 0 { takeLabel(candidate, when: isLabelProvider) }
                case .openCodeGo, .openRouter, .tokenHarbor:
                    if drawn != .hidden { takeLabel(candidate, when: isLabelProvider) }
                }
            }
        }

        if !config.links.isEmpty {
            sections.append(.links(LinksSection(items: linkItems(config.links))))
        }

        // The Snapshot JSON carries whole seconds, so the built
        // Snapshot's generatedAt is truncated to the second: the value
        // handed to bar-kit's renderer in memory then equals the one
        // decoded back from the Snapshot file, fraction and all.
        let generatedAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let snapshot = Snapshot(
            source: "usage-bar",
            title: "Usage",
            generatedAt: generatedAt,
            refreshSeconds: config.refreshSeconds,
            label: label(config: config, windows: labelWindows, firstFetchDone: firstFetchDone),
            sections: sections
        )
        return UsageSnapshot(
            snapshot: snapshot,
            piProvidersBySectionID: piProvidersBySectionID
        )
    }

    /// The section id a login's card carries: the fixed ids as before,
    /// `codex:<login>` per seat, the bare pi login name for OpenRouter
    /// and Token Harbor, and the reader id for OpenCode Go, so a second
    /// OpenCode Go login keeps its own id.
    private static func sectionID(provider: Config.Provider, login: PiChainsAnswer.Login) -> String {
        switch provider {
        case .claude: return "claude"
        case .gemini: return "gemini"
        case .museCode: return "muse"
        case .openCodeGo: return login.id
        case .codex: return "codex:\(login.piLoginName)"
        case .openRouter, .tokenHarbor: return login.piLoginName
        }
    }

    /// A Codex seat's email, its subtitle and its sort key.
    private static func seatEmail(_ login: PiChainsAnswer.Login) -> String {
        login.accountName ?? login.piLoginName
    }

    /// The subtitle a showing card carries: the plan as the menu showed
    /// it (Claude's capitalised here, because the reader gives it in
    /// lower case), a seat's email, or nothing.
    private static func subtitle(provider: Config.Provider, login: PiChainsAnswer.Login) -> String? {
        switch provider {
        case .claude:
            return login.plan.map { $0.capitalized }
        case .codex:
            return seatEmail(login)
        default:
            // OpenRouter never reaches here: its balance card is drawn
            // by its own case above, with the "credits" subtitle.
            return login.plan
        }
    }

    /// The subtitle a failure notice carries: a seat's email and
    /// OpenRouter's "credits", as failures showed before; nothing else.
    private static func fallbackSubtitle(provider: Config.Provider, login: PiChainsAnswer.Login) -> String? {
        switch provider {
        case .codex:
            return seatEmail(login)
        case .openRouter:
            return "credits"
        default:
            return nil
        }
    }

    /// How old a showing card's numbers are, as pi's footer writes it:
    /// whole minutes below an hour ("8m old"), hours and the minutes past
    /// them at an hour and more ("1h4m old"), never seconds. Nil while the
    /// card's newest number — its newest window, or its balance where it
    /// has one — is no older than the refresh interval plus two minutes,
    /// so at the default interval the age appears after three minutes and
    /// a longer interval chosen in the settings does not mark every card
    /// as old. A good check renews the newest number, and the age leaves
    /// the subtitle again. A card with no dated number has no age.
    private static func ageText(
        for login: PiChainsAnswer.Login, now: Date, refreshSeconds: Int
    ) -> String? {
        let checkedAts = login.windows.compactMap(\.checkedAt) + [login.balance?.checkedAt].compactMap { $0 }
        guard let newest = checkedAts.max() else { return nil }
        let ageSeconds = now.timeIntervalSince(newest)
        guard ageSeconds > TimeInterval(refreshSeconds + 120) else { return nil }
        let minutes = Int(ageSeconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h\(minutes % 60)m old" : "\(minutes)m old"
    }

    /// A card's subtitle with its age after it: "Max \u{00B7} 8m old" where
    /// the card has a subtitle, and the age alone ("8m old") where it has
    /// none. No age leaves the subtitle as it was.
    private static func withAge(_ subtitle: String?, _ age: String?) -> String? {
        guard let age else { return subtitle }
        guard let subtitle, !subtitle.isEmpty else { return age }
        return "\(subtitle) \u{00B7} \(age)"
    }

    /// A card's heading: the provider's title, and the pi login in
    /// parentheses when more than one login of a login-per-name provider
    /// shows, so two OpenRouter cards read "OpenRouter (openrouter)" and
    /// "OpenRouter (orfree)". One showing login keeps the plain title.
    private static func cardTitle(
        provider: Config.Provider, providerTitle: String,
        login: PiChainsAnswer.Login, showing: Int
    ) -> String {
        switch provider {
        case .openCodeGo, .openRouter, .tokenHarbor:
            return showing > 1 ? "\(providerTitle) (\(login.piLoginName))" : providerTitle
        default:
            return providerTitle
        }
    }

    /// The windows the menu bar label reads from one showing login, in
    /// reader window ids: its windows, or its balance as the one
    /// `balance` window OpenRouter's label shows.
    private static func labelWindowsFor(
        provider: Config.Provider, login: PiChainsAnswer.Login
    ) -> [UsageWindow]? {
        if provider == .openRouter {
            return login.balance?.usedFraction.map {
                [UsageWindow(id: OpenRouter.balanceWindowID, label: "Balance", usedFraction: $0, resetsAt: nil)]
            }
        }
        return login.windows.map {
            UsageWindow(id: $0.id, label: windowLabel($0.id), usedFraction: $0.usedFraction, resetsAt: $0.resetsAt)
        }
    }

    /// The display name of a reader window id, as the menus named the
    /// same windows from the providers' own replies.
    private static func windowLabel(_ id: String) -> String {
        switch id {
        case "five_hour": return "5 Hour"
        case "weekly": return "Weekly"
        case "monthly": return "Monthly"
        case "seven_day_opus": return "Weekly Opus"
        case "seven_day_sonnet": return "Weekly Sonnet"
        default: return id.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    // MARK: - An old poll as a reader answer, for the poll tests

    /// An old poll as the reader answer it would have been: a success is
    /// a good check with its windows (ids mapped to the reader's), a
    /// failure a failed check with the old error's words as its reason,
    /// and a nil result a signed-out login with no card. The demo draws
    /// a fixed reader answer of its own; the poll tests draw through this.
    private static func answer(from poll: Poll) -> PiChainsAnswer {
        func subscriptionLogin(
            provider: Config.Provider, id: String, piLogins: [String],
            result: Result<SubscriptionUsage, Error>?, accountName: String? = nil
        ) -> PiChainsAnswer.Login {
            let check: PiChainsAnswer.Check
            var windows: [PiChainsAnswer.Window] = []
            var plan: String?
            var note: String?
            var resetCredits: [ResetCredit] = []
            switch result {
            case nil:
                check = PiChainsAnswer.Check(state: "signed-out", checkedAt: nil, reason: nil)
            case .failure(let error):
                check = PiChainsAnswer.Check(
                    state: "failed", checkedAt: nil, reason: error.localizedDescription)
            case .success(let usage):
                check = PiChainsAnswer.Check(state: "good", checkedAt: nil, reason: nil)
                windows = usage.windows.map { window in
                    PiChainsAnswer.Window(
                        id: provider.facts.windowID(window),
                        usedFraction: window.usedFraction,
                        resetsAt: window.resetsAt, checkedAt: nil)
                }
                plan = usage.plan
                note = usage.note
                resetCredits = usage.resetCredits
            }
            return PiChainsAnswer.Login(
                id: id, provider: provider.rawValue, piLogins: piLogins,
                plan: accountName == nil ? plan : nil, accountName: accountName,
                windows: windows, balance: nil, check: check,
                resetCredits: resetCredits, note: note)
        }

        var logins: [PiChainsAnswer.Login] = []
        if let claude = poll.claude {
            logins.append(subscriptionLogin(
                provider: .claude, id: "claude",
                piLogins: ["anthropic", "claude-bridge"], result: claude))
        }
        if let go = poll.openCodeGo {
            logins.append(subscriptionLogin(
                provider: .openCodeGo, id: "opencode-go",
                piLogins: ["opencode-go"], result: go))
        }
        if let gemini = poll.gemini {
            logins.append(subscriptionLogin(
                provider: .gemini, id: "gemini",
                piLogins: ["antigravity"], result: gemini))
        }
        if let muse = poll.museCode {
            logins.append(subscriptionLogin(
                provider: .museCode, id: "muse",
                piLogins: ["muse-sdk"], result: muse))
        }
        for seat in poll.codexSeats {
            logins.append(subscriptionLogin(
                provider: .codex, id: "codex:\(seat.login)",
                piLogins: [seat.login], result: seat.result, accountName: seat.email))
        }
        for login in poll.openRouter {
            let check: PiChainsAnswer.Check
            var balance: PiChainsAnswer.Balance?
            switch login.result {
            case nil:
                check = PiChainsAnswer.Check(state: "signed-out", checkedAt: nil, reason: nil)
            case .failure(let error):
                check = PiChainsAnswer.Check(
                    state: "failed", checkedAt: nil, reason: error.localizedDescription)
            case .success(let credits):
                check = PiChainsAnswer.Check(state: "good", checkedAt: nil, reason: nil)
                balance = PiChainsAnswer.Balance(
                    remaining: credits.remaining, totalCredits: credits.totalCredits,
                    totalUsage: credits.totalUsage, checkedAt: nil)
            }
            logins.append(PiChainsAnswer.Login(
                id: "openrouter:\(login.login)", provider: Config.Provider.openRouter.rawValue,
                piLogins: [login.login], plan: nil, accountName: nil,
                windows: [], balance: balance, check: check))
        }
        for login in poll.tokenHarbor {
            logins.append(subscriptionLogin(
                provider: .tokenHarbor, id: "tokenharbor:\(login.login)",
                piLogins: [login.login], result: login.result))
        }
        return PiChainsAnswer(checkedAt: nil, logins: logins)
    }

    /// A seat's banked resets as figures following its meters: each named
    /// by the reset's title, its value counting down to the expiry, orange
    /// within two days of expiring, as the menu draws them today.
    private static func resetCreditsSection(id: String, credits: [ResetCredit], now: Date) -> FiguresSection {
        FiguresSection(
            id: "\(id)-resets",
            title: credits.count == 1 ? "1 reset available" : "\(credits.count) resets available",
            items: credits.enumerated().map { index, credit in
                FigureItem(
                    id: "reset-\(index + 1)",
                    name: credit.title,
                    value: SnapshotValue(
                        text: credit.expiresAt.map {
                            TickingTime.text(
                                seconds: Int($0.timeIntervalSince(now)), countingDown: true
                            )
                        } ?? "no expiry date",
                        color: resetColor(credit, now: now),
                        until: millisecondDate(credit.expiresAt)
                    )
                )
            }
        )
    }

    private static func resetColor(_ credit: ResetCredit, now: Date) -> SnapshotColor? {
        guard let expiresAt = credit.expiresAt,
              expiresAt.timeIntervalSince(now) < 2 * 86400
        else { return nil }
        return .orange
    }

    // MARK: - Links

    /// One item per link card, in config order, with a stable id made from
    /// the card's title (suffixed on a collision, so two cards of one title
    /// still carry different ids).
    private static func linkItems(_ links: [Config.Link]) -> [LinkItem] {
        var usedIDs: Set<String> = []
        return links.enumerated().map { index, link in
            var id = slug(link.title)
            if id.isEmpty || usedIDs.contains(id) {
                id = "\(id.isEmpty ? "link" : id)-\(index + 1)"
            }
            usedIDs.insert(id)
            return LinkItem(id: id, title: link.title, url: link.url)
        }
    }

    private static func slug(_ title: String) -> String {
        title.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { result, character in
                if character == "-", result.hasSuffix("-") || result.isEmpty { return }
                result.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: - Label

    /// The menu bar label text as today (`MenuBarLabel`), colored by the
    /// worse of the windows it is made from.
    private static func label(
        config: Config, windows: [UsageWindow]?, firstFetchDone: Bool
    ) -> SnapshotLabel {
        let text = MenuBarLabel.text(
            provider: config.menuBar, windows: windows, firstFetchDone: firstFetchDone
        )
        let labelWindows = (windows ?? []).filter {
            config.menuBar.menuBarWindowIDs.contains($0.id)
        }
        // `color(for:)` only ever gets worse as the fraction grows, so the
        // worst window's fraction decides the label's color on its own.
        let color = labelWindows.map(\.usedFraction).max().map(color(for:))
        return SnapshotLabel(text: text, color: color)
    }

    /// A date cut to the millisecond precision the Snapshot JSON
    /// carries. A date with finer precision (a provider's microsecond
    /// fraction, say) would come back from the Snapshot file a
    /// fraction of a millisecond different from the Snapshot handed
    /// to the renderer in memory, so the builder cuts every date it
    /// puts in the Snapshot — reset times and the resets' expiries
    /// here, `generatedAt` to the whole second above — and the two
    /// values stay equal.
    private static func millisecondDate(_ date: Date?) -> Date? {
        guard let date else { return nil }
        return Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
    }

    // MARK: - Wording the menu already uses

    /// Green below 60 percent used, orange from 60, red from 85, as the
    /// menu colors its bars today.
    private static func color(for fraction: Double) -> SnapshotColor {
        if fraction >= 0.85 { return .red }
        if fraction >= 0.6 { return .orange }
        return .green
    }

    /// The menu's percent wording: one decimal below ten percent, whole
    /// percents from ten up (`12%`, `4.5%`).
    private static func percentText(_ fraction: Double) -> String {
        let pct = fraction * 100
        return pct < 10 ? String(format: "%.1f%%", pct) : String(format: "%.0f%%", pct)
    }

    private static func dollarText(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
