import Foundation

/// Claude subscription limits, read with an OAuth token someone else keeps fresh.
///
/// Two places hold one: pi's `anthropic` login in auth.json (pi refreshes it
/// when it talks to Claude directly, as on the work Mac) and Claude Code's
/// Keychain item "Claude Code-credentials" (Claude Code refreshes it when it
/// runs, as under pi's claude-bridge on the home Mac). Whichever token is
/// unexpired wins. The bar never refreshes either: rotating a refresh token
/// it does not own would sign its owner out.
public enum Claude {
    static let usageURL = "https://api.anthropic.com/api/oauth/usage"

    /// Windows shown, in display order. The API also returns many codenamed
    /// fields (promotions, experiments); those are ignored.
    static let windows: [(key: String, label: String)] = [
        ("five_hour", "5 Hour"),
        ("seven_day", "Weekly"),
        ("seven_day_opus", "Weekly Opus"),
        ("seven_day_sonnet", "Weekly Sonnet"),
    ]

    /// The two windows the menu bar shows, in display order: the five-hour then
    /// the overall weekly. The per-model weekly windows stay in the dropdown.
    static let menuBarWindowIDs = windows.prefix(2).map(\.key)

    static func fetch(credentials: Credentials) async throws -> SubscriptionUsage {
        let pi = credentials.piAuth["anthropic"]
        let claudeCode = credentials.keychain(service: "Claude Code-credentials")
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .flatMap { $0["claudeAiOauth"] as? [String: Any] }
        let now = Date().timeIntervalSince1970 * 1000
        let candidates: [(token: String?, expiresMs: Double?)] = [
            (pi?["access"] as? String, (pi?["expires"] as? NSNumber)?.doubleValue),
            (claudeCode?["accessToken"] as? String, (claudeCode?["expiresAt"] as? NSNumber)?.doubleValue),
        ]
        guard let token = candidates.first(where: { $0.token != nil && ($0.expiresMs ?? .infinity) > now })?.token else {
            throw UsageError.missingCredential("no unexpired Claude token in pi or Claude Code")
        }
        // Only Claude Code records the plan; pi's login does not, so its card shows none.
        let plan = claudeCode?["subscriptionType"] as? String
        let body = try await HTTP.get(usageURL, headers: [
            "Authorization": "Bearer \(token)",
            "anthropic-beta": "oauth-2025-04-20",
        ], what: "Claude usage")
        return SubscriptionUsage(
            name: "Claude",
            plan: plan.map { $0.capitalized },
            windows: try parse(body)
        )
    }

    /// The result to keep after a poll. A success always replaces the
    /// previous result. A failed request or a missing credential keeps
    /// the last good windows when the previous result is a success, so
    /// one bad refresh does not replace the menu bar's percentages
    /// with ?. When there is no last good result to keep — the previous
    /// result is nil or itself a failure — the poll's result stands as
    /// it is: a failure stays a failure, so the menu and the Snapshot
    /// show it as a red notice (as when Claude's first check after the
    /// bar starts answers HTTP 429) until a check succeeds, and a nil
    /// poll (a missing or expired sign-in) stays nil, so Claude stays
    /// hidden.
    public static func keepingLastGood(
        _ previous: Result<SubscriptionUsage, Error>?,
        after poll: Result<SubscriptionUsage, Error>?
    ) -> Result<SubscriptionUsage, Error>? {
        if case .success = poll { return poll }
        if case .success = previous { return previous }
        return poll
    }

    /// `utilization` is a percent (0-100); a window is null when the plan
    /// doesn't have it.
    public static func parse(_ data: Data) throws -> [UsageWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageError.badResponse("Claude usage")
        }
        return windows.compactMap { spec in
            guard let window = root[spec.key] as? [String: Any],
                  let percent = (window["utilization"] as? NSNumber)?.doubleValue
            else { return nil }
            return UsageWindow(
                id: spec.key,
                label: spec.label,
                usedFraction: percent / 100,
                resetsAt: parseISODate(window["resets_at"] as? String)
            )
        }
    }
}
