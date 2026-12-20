import Foundation

/// Token Harbor's Agent Pass allowance, read from its free allowance check
/// with the key pi keeps for it. usage-bar never refreshes or writes that
/// key: it reads it the way pi reads it and logs nothing.
public enum TokenHarbor {
    static let usageURL = "https://tokenharbor.ai/api/cli/free-tier"

    /// Every model-list provider at an address starting with this is one
    /// Token Harbor login, whatever its name: Token Harbor is recognised by
    /// address, never by name.
    static let addressPrefix = "https://tokenharbor.ai/"

    /// The model list pi keeps beside its auth file.
    static let modelsFileName = "models.json"

    /// The one window the Pass reports and the card shows: its weekly use.
    static let weeklyWindowID = "weekly"

    /// The one window the menu bar shows, in display order.
    static let menuBarWindowIDs = [weeklyWindowID]

    /// One Token Harbor login: the pi provider name from the model list and
    /// the key resolved as pi resolves it. The key is never logged.
    struct Login: Equatable, Sendable {
        let name: String
        let key: String
    }

    /// Every Token Harbor login in pi's model list, in pi-name order. A
    /// provider with no key is left out, so a missing key shows no card.
    static func logins(from credentials: Credentials) -> [Login] {
        let modelsFile = credentials.piAuthFile
            .deletingLastPathComponent()
            .appendingPathComponent(modelsFileName)
        guard let data = try? Data(contentsOf: modelsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [String: Any]
        else { return [] }
        return providers.keys.sorted().compactMap { name in
            guard let provider = providers[name] as? [String: Any],
                  let baseURL = provider["baseUrl"] as? String,
                  baseURL.hasPrefix(addressPrefix),
                  let key = apiKey(named: name, in: provider, credentials: credentials)
            else { return nil }
            return Login(name: name, key: key)
        }
    }

    /// The first Token Harbor login, or nil when none is signed in. This
    /// Bead draws one card; one per login comes later in the Epic.
    static func firstLogin(from credentials: Credentials) -> Login? {
        logins(from: credentials).first
    }

    /// One model-list provider's key, read as pi reads it: an api_key entry
    /// of the same name in pi's auth file wins; then a value starting with
    /// `!` is a shell command whose trimmed output is the key; then a value
    /// naming a set environment variable is that variable; anything else is
    /// the key itself.
    static func apiKey(
        named name: String, in provider: [String: Any], credentials: Credentials
    ) -> String? {
        if let piKey = credentials.piApiKey(provider: name) { return piKey }
        guard let value = provider["apiKey"] as? String, !value.isEmpty else { return nil }
        if value.hasPrefix("!") {
            return credentials.shell(String(value.dropFirst()))
        }
        if let fromEnvironment = credentials.env(value) { return fromEnvironment }
        return value
    }

    static func fetch(key: String) async throws -> SubscriptionUsage {
        let body = try await HTTP.get(usageURL, headers: [
            "Authorization": "Bearer \(key)",
            "Accept": "application/json",
        ], what: "Token Harbor usage")
        return try parse(body)
    }

    /// The allowance answer as the Pass's one weekly window. `plan_used_pct`
    /// is the percent of the Pass used (0-100) and `reset_at` is when it
    /// resets; the free-model allowance (`used_pct`, `exhausted`) is not
    /// shown. `plan_name`, when reported, is the card's subtitle.
    public static func parse(_ data: Data) throws -> SubscriptionUsage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let percent = (root["plan_used_pct"] as? NSNumber)?.doubleValue
        else { throw UsageError.badResponse("Token Harbor usage") }
        let plan = (root["plan_name"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return SubscriptionUsage(
            name: "Token Harbor",
            plan: plan,
            windows: [UsageWindow(
                id: weeklyWindowID,
                label: "Weekly",
                usedFraction: percent / 100,
                resetsAt: parseISODate(root["reset_at"] as? String)
            )]
        )
    }
}
