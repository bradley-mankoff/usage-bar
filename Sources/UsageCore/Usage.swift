import Foundation

/// One rate-limit window the menu bar label reads: its reader window id,
/// its display name, how much of it is used and when it resets. The label
/// is the only reader of this type now that the numbers themselves come
/// from pi-chains' answer as `PiChainsAnswer.Window`s.
public struct UsageWindow: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var usedFraction: Double
    public var resetsAt: Date?

    public init(id: String, label: String, usedFraction: Double, resetsAt: Date?) {
        self.id = id
        self.label = label
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
    }
}

/// A banked reset that clears a subscription's limits when redeemed, e.g.
/// Codex's "Full reset (Weekly + 5 hr)". Unused ones expire. pi-chains'
/// reader reports these; usage-bar only draws them.
public struct ResetCredit: Equatable, Sendable {
    public var title: String
    public var expiresAt: Date?

    public init(title: String, expiresAt: Date?) {
        self.title = title
        self.expiresAt = expiresAt
    }
}

/// ISO 8601 with or without fractional seconds; a provider answer may
/// carry microseconds, which ISO8601DateFormatter rejects, so the
/// fraction is trimmed first.
func parseISODate(_ text: String?) -> Date? {
    guard let text else { return nil }
    let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    return ISO8601DateFormatter().date(from: trimmed)
}
