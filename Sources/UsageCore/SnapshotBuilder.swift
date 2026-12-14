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

/// The Snapshot builder: the one function the app, the snapshot program and
/// the tests call to turn the configuration, each provider's result, the
/// Codex seats and the time into the Snapshot they all show, so the menu,
/// the file and the program cannot drift. The app passes its held results
/// (Claude's last good numbers carry through as they do into the menu); the
/// snapshot program passes one fresh poll.
///
/// Sections follow the config's provider order, Codex seats sorted by
/// email as today, links last. A missing or expired sign-in (a nil result)
/// has no section, as in the menu; another failure is a red notice naming
/// the account and the plain error. Nothing taken from a credential appears
/// except a Codex seat's email and its pi login name, as the menu shows
/// them today.
public enum SnapshotBuilder {
    public static func build(config: Config, poll: Poll, now: Date) -> UsageSnapshot {
        build(config: config, poll: poll, now: now, firstFetchDone: true)
    }

    /// The Snapshot before the first poll has answered: the same
    /// sections an empty poll builds (the configured links, and no
    /// account yet), but its label is the ellipsis the menu bar showed
    /// from launch until the first poll answered. The app hands this
    /// Snapshot to bar-kit's model when it creates the store, because
    /// bar-kit's label view draws nothing while the model holds no
    /// Snapshot at all — a blank menu bar item cannot be clicked, so
    /// Quit would be unreachable until the first refresh finished.
    public static func buildBeforeFirstPoll(config: Config, now: Date) -> UsageSnapshot {
        build(config: config, poll: Poll(), now: now, firstFetchDone: false)
    }

    private static func build(
        config: Config, poll: Poll, now: Date, firstFetchDone: Bool
    ) -> UsageSnapshot {
        var builder = Builder()
        let codexSeats = poll.codexSeats.sorted { $0.email < $1.email }

        for provider in config.providers {
            switch provider {
            case .claude:
                builder.appendSubscription(
                    id: "claude", title: Config.Provider.claude.title, fallbackSubtitle: nil,
                    result: poll.claude,
                    windowID: { $0.id == "seven_day" ? "weekly" : $0.id },
                    piProviders: ["anthropic", "claude-bridge"]
                )
            case .openCodeGo:
                builder.appendSubscription(
                    id: "opencode-go", title: Config.Provider.openCodeGo.title, fallbackSubtitle: nil,
                    result: poll.openCodeGo,
                    windowID: { $0.id == "rolling" ? "five_hour" : $0.id },
                    piProviders: ["opencode-go"]
                )
            case .codex:
                for seat in codexSeats {
                    let sectionID = "codex:\(seat.login)"
                    guard let usage = builder.appendSubscription(
                        id: sectionID, title: Config.Provider.codex.title,
                        fallbackSubtitle: seat.email,
                        result: seat.result,
                        windowID: codexWindowID,
                        piProviders: [seat.login]
                    ), !usage.resetCredits.isEmpty else { continue }
                    builder.append(.figures(resetCreditsSection(id: sectionID, credits: usage.resetCredits, now: now)))
                }
            case .openRouter:
                builder.appendOpenRouter(poll.openRouter)
            }
        }

        if !config.links.isEmpty {
            builder.append(.links(LinksSection(items: linkItems(config.links))))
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
            label: label(config: config, poll: poll, codexSeats: codexSeats, firstFetchDone: firstFetchDone),
            sections: builder.sections
        )
        return UsageSnapshot(
            snapshot: snapshot,
            piProvidersBySectionID: builder.piProvidersBySectionID
        )
    }

    /// The sections gathered so far and which pi logins each meters section
    /// covers, so the two travel together while the Snapshot is built
    /// instead of being passed from helper to helper.
    private struct Builder {
        private(set) var sections: [SnapshotSection] = []
        private(set) var piProvidersBySectionID: [String: [String]] = [:]

        mutating func append(_ section: SnapshotSection) {
            sections.append(section)
        }

        // MARK: - Subscription sections

        /// Appends one account's section: nothing for a nil result (no sign-in,
        /// or an expired one), a red notice for another failure, and a meters
        /// section for a success, followed where the menu shows them by the
        /// subscription note as an orange notice and, for a signed-in account
        /// with no windows, the menu's "No rate-limit windows reported." as a
        /// gray notice. Both notices are bar-kit types with no title of their
        /// own, so they survive `Snapshot.decode` and draw under the account's
        /// meters without repeating its heading; the note notice also covers a
        /// seat with no meter item to carry a note. Returns the successful
        /// usage, if any, so Codex seats can follow with their banked resets.
        @discardableResult
        mutating func appendSubscription(
            id: String, title: String, fallbackSubtitle: String?,
            result: Result<SubscriptionUsage, Error>?,
            windowID: (UsageWindow) -> String,
            piProviders: [String]
        ) -> SubscriptionUsage? {
            guard let result else { return nil }
            switch result {
            case .failure(let error):
                appendFailure(id: id, title: title, subtitle: fallbackSubtitle, error: error)
                return nil
            case .success(let usage):
                sections.append(.meters(MetersSection(
                    id: id, title: title, subtitle: usage.plan ?? fallbackSubtitle,
                    items: usage.windows.map { window in
                        MeterItem(
                            id: windowID(window), name: window.label,
                            fraction: window.usedFraction,
                            value: SnapshotValue(
                                text: "\(SnapshotBuilder.percentText(window.usedFraction)) used",
                                value: window.usedFraction * 100,
                                unit: "%",
                                color: SnapshotBuilder.color(for: window.usedFraction)
                            ),
                            resetsAt: SnapshotBuilder.millisecondDate(window.resetsAt)
                        )
                    }
                )))
                piProvidersBySectionID[id] = piProviders
                if let note = usage.note {
                    sections.append(.notice(NoticeSection(
                        id: "\(id)-note", text: note, color: .orange
                    )))
                }
                if usage.windows.isEmpty {
                    sections.append(.notice(NoticeSection(
                        id: "\(id)-no-windows",
                        text: "No rate-limit windows reported.", color: .gray
                    )))
                }
                return usage
            }
        }

        mutating func appendOpenRouter(_ result: Result<OpenRouter.Credits, Error>?) {
            guard let result else { return }
            switch result {
            case .failure(let error):
                appendFailure(
                    id: "openrouter", title: Config.Provider.openRouter.title,
                    subtitle: "credits", error: error
                )
            case .success(let credits):
                sections.append(.meters(MetersSection(
                    id: "openrouter", title: Config.Provider.openRouter.title, subtitle: "credits",
                    items: [MeterItem(
                        id: OpenRouter.balanceWindowID, name: "Balance",
                        fraction: credits.usedFraction,
                        value: SnapshotValue(
                            text: "$\(SnapshotBuilder.dollarText(credits.remaining)) left of $\(SnapshotBuilder.dollarText(credits.totalCredits))",
                            value: credits.remaining,
                            color: credits.usedFraction.map(SnapshotBuilder.color(for:))
                        )
                    )]
                )))
                piProvidersBySectionID["openrouter"] = ["openrouter"]
            }
        }

        /// One account's failure as a red notice naming the account and the
        /// plain error, shared by the subscription and OpenRouter sections.
        private mutating func appendFailure(
            id: String, title: String, subtitle: String?, error: Error
        ) {
            append(.notice(NoticeSection(
                id: id, title: title, subtitle: subtitle,
                text: error.localizedDescription, color: .red
            )))
        }
    }

    /// Every Codex seat's five-hour window is its primary window and its
    /// weekly window its secondary; any other window keeps the provider's
    /// own key, without the `openai-codex:` prefix `parse` puts on it.
    private static func codexWindowID(_ window: UsageWindow) -> String {
        switch window.id {
        case "openai-codex:primary_window": return "five_hour"
        case "openai-codex:secondary_window": return "weekly"
        default: return window.id.replacingOccurrences(of: "openai-codex:", with: "")
        }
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
        config: Config, poll: Poll, codexSeats: [SeatPoll], firstFetchDone: Bool
    ) -> SnapshotLabel {
        let windows = menuBarWindows(config: config, poll: poll, codexSeats: codexSeats)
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

    /// The configured provider's windows, from that provider's result: a
    /// Codex label reads the first seat (seats sorted by email), an
    /// OpenRouter label its balance as one window.
    private static func menuBarWindows(
        config: Config, poll: Poll, codexSeats: [SeatPoll]
    ) -> [UsageWindow]? {
        switch config.menuBar {
        case .claude:
            guard case .success(let usage)? = poll.claude else { return nil }
            return usage.windows
        case .openCodeGo:
            guard case .success(let usage)? = poll.openCodeGo else { return nil }
            return usage.windows
        case .codex:
            guard let result = codexSeats.first?.result,
                  case .success(let usage) = result
            else { return nil }
            return usage.windows
        case .openRouter:
            guard case .success(let credits)? = poll.openRouter,
                  let window = credits.window
            else { return nil }
            return [window]
        }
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
