import Foundation

/// OpenRouter pay-as-you-go credits, in dollars.
public enum OpenRouter {
    /// The menu bar treats the credit balance as this one window.
    public static let balanceWindowID = "balance"

    public struct Credits: Equatable, Sendable {
        public let totalCredits: Double
        public let totalUsage: Double

        public init(totalCredits: Double, totalUsage: Double) {
            self.totalCredits = totalCredits
            self.totalUsage = totalUsage
        }

        public var remaining: Double { totalCredits - totalUsage }

        public var usedFraction: Double? {
            guard totalCredits > 0 else { return nil }
            return min(max(totalUsage / totalCredits, 0), 1)
        }

        /// The balance as one window, so the menu bar can show a percentage
        /// when OpenRouter is the configured `menuBar` provider.
        public var window: UsageWindow? {
            guard let usedFraction else { return nil }
            return UsageWindow(
                id: OpenRouter.balanceWindowID, label: "Balance",
                usedFraction: usedFraction, resetsAt: nil
            )
        }
    }

    static func fetch(key: String) async throws -> Credits {
        let body = try await HTTP.get("https://openrouter.ai/api/v1/credits", headers: [
            "Authorization": "Bearer \(key)",
        ], what: "OpenRouter credits")
        return try parse(body)
    }

    /// Response shape: `{"data": {"total_credits": 20, "total_usage": 3.37}}`.
    public static func parse(_ data: Data) throws -> Credits {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let total = (payload["total_credits"] as? NSNumber)?.doubleValue,
              let used = (payload["total_usage"] as? NSNumber)?.doubleValue
        else { throw UsageError.badResponse("OpenRouter credits") }
        return Credits(totalCredits: total, totalUsage: used)
    }

    /// Every OpenRouter login, in pi-name order: each `api_key` entry in
    /// pi's auth file whose key begins `sk-or-`, named by its pi provider
    /// name, and `OPENROUTER_API_KEY` as the login named `openrouter` (it
    /// wins over an auth entry of that name, as it always has). A login
    /// with no key is left out, so a missing key shows no card.
    static func logins(from credentials: Credentials) -> [PiLogin] {
        var keys: [String: String] = [:]
        for (name, entry) in credentials.piAuth {
            guard entry["type"] as? String == "api_key",
                  let key = entry["key"] as? String, key.hasPrefix("sk-or-")
            else { continue }
            keys[name] = key
        }
        if let environmentKey = credentials.env("OPENROUTER_API_KEY") {
            keys["openrouter"] = environmentKey
        }
        return keys.sorted { $0.key < $1.key }
            .map { PiLogin(name: $0.key, key: $0.value) }
    }
}
