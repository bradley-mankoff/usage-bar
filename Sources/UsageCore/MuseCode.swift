import Foundation

/// Muse Code plan limits, read only by running Meta's own
/// `muse usage --json` as a bounded subprocess through the shared
/// `VendorProgram` runner. usage-bar never reads the Muse sign-in and
/// never calls a Meta address itself: muse owns its credential, exactly
/// as when it is run by hand. The run sets `MUSE_NO_AUTO_UPDATE=1`, so
/// the muse launcher starts no background update, and `MUSE_LOGIN=0`,
/// so it never starts a device sign-in.
public enum MuseCode {
    /// How long one muse run may take before it is stopped.
    static let usageTimeout: TimeInterval = 30

    /// Where muse is found on this Mac: Meta's installer puts it in
    /// `~/.local/bin`, Homebrew in `/opt/homebrew/bin`, in that order;
    /// never the shell's PATH, which the login job does not have.
    static var liveMuseCandidates: [URL] {
        [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/muse"),
            URL(fileURLWithPath: "/opt/homebrew/bin/muse"),
        ]
    }

    /// One window shown: its Snapshot id, its card label, and the key
    /// under `allowance` that carries it.
    private struct WindowSpec {
        let id: String
        let label: String
        let key: String
    }

    /// The windows shown, in display order: `allowance.window` is the
    /// five-hour window and `allowance.weekly` the weekly one.
    private static let windows: [WindowSpec] = [
        WindowSpec(id: "five_hour", label: "5 Hour", key: "window"),
        WindowSpec(id: "weekly", label: "Weekly", key: "weekly"),
    ]

    /// The two windows the menu bar shows, in display order: the five-hour
    /// then the weekly, like the other plans'. Derived from `windows`,
    /// next to the parser that emits them, so a renamed window cannot
    /// drift from the bar text.
    static let menuBarWindowIDs = windows.prefix(2).map(\.id)

    /// Runs `muse usage --json` once through the shared vendor-program
    /// runner (closed standard input, a private temporary working folder,
    /// the timeout above and the runner's output cap), and parses what
    /// it prints. No muse at any candidate path is a missing sign-in.
    static func fetch(credentials: Credentials) async throws -> SubscriptionUsage {
        let result: VendorProgram.Output
        do {
            result = try await VendorProgram.run(
                candidates: credentials.museExecutableCandidates,
                arguments: ["usage", "--json"],
                environmentAdditions: [
                    "MUSE_NO_AUTO_UPDATE": "1",
                    "MUSE_LOGIN": "0",
                ],
                timeout: credentials.museUsageTimeout)
        } catch let error as VendorProgram.Failure {
            throw error.usageError(what: "Muse Code usage", noProgram: "no muse program")
        }
        guard result.exitCode == 0 else {
            throw unusable(result.combinedText)
        }
        return try parse(result.stdout)
    }

    /// One `muse usage --json` output as the Muse Code plan's usage, in
    /// the shape the captured fixture shows. A window's used fraction
    /// is its `usedPercent` over 100, kept between 0 and 1; a window
    /// that is absent or has no `usedPercent` is left out rather than
    /// shown as 0 percent, and a missing or zero `resetsAtMs` means no
    /// reset time. The plan name is `allowance.tier` with a leading
    /// "Muse Code " removed, and no plan name when the tier is empty.
    ///
    /// A null allowance throws `missingCredential`, which the poller
    /// hides: there is no plan to show. Output that cannot be read
    /// throws `badResponse`, unless it says muse is not signed in, which
    /// is also a missing sign-in.
    public static func parse(_ data: Data) throws -> SubscriptionUsage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw unusable(String(decoding: data, as: UTF8.self)) }
        if root["allowance"] is NSNull {
            throw UsageError.missingCredential("no Muse Code allowance in muse usage")
        }
        guard let allowance = root["allowance"] as? [String: Any] else {
            throw UsageError.badResponse("Muse Code usage")
        }
        let windows = Self.windows.compactMap { wanted in
            window(from: allowance[wanted.key] as? [String: Any], spec: wanted)
        }
        return SubscriptionUsage(
            name: "Muse Code",
            plan: plan(in: allowance),
            windows: windows
        )
    }

    /// One allowance window as a shown window, or nil when it is absent
    /// or carries no `usedPercent`, so it is left out instead of shown.
    private static func window(
        from raw: [String: Any]?, spec: WindowSpec
    ) -> UsageWindow? {
        guard let raw,
              let usedPercent = (raw["usedPercent"] as? NSNumber)?.doubleValue
        else { return nil }
        return UsageWindow(
            id: spec.id,
            label: spec.label,
            usedFraction: min(max(usedPercent / 100, 0), 1),
            resetsAt: resetTime(in: raw)
        )
    }

    /// A window's reset time: `resetsAtMs` is milliseconds since the Unix
    /// epoch, and a missing or zero value means no reset time.
    private static func resetTime(in window: [String: Any]) -> Date? {
        guard let milliseconds = (window["resetsAtMs"] as? NSNumber)?.doubleValue,
              milliseconds > 0
        else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    /// The plan name: `allowance.tier` with a leading "Muse Code "
    /// removed, so "Muse Code Everyday Usage" shows as "Everyday Usage";
    /// an empty tier (or no tier) shows no plan name.
    private static func plan(in allowance: [String: Any]) -> String? {
        guard let tier = allowance["tier"] as? String else { return nil }
        let trimmed = tier.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrefix = trimmed.hasPrefix("Muse Code ")
            ? String(trimmed.dropFirst("Muse Code ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        return withoutPrefix.isEmpty ? nil : withoutPrefix
    }

    /// The error for muse output that cannot be used: no Muse sign-in
    /// when the output says so, which hides the card, and a plain bad
    /// response otherwise.
    private static func unusable(_ text: String) -> UsageError {
        hidesCard(text)
            ? .missingCredential("muse reports no Muse sign-in")
            : .badResponse("Muse Code usage")
    }

    /// Output that means there is no Muse sign-in to show: muse signed
    /// out prints "muse usage: not logged in: run muse login first" and
    /// exits 1. Anything else unreadable is a plain error, not a hidden
    /// card.
    private static func hidesCard(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("not logged in") || lowered.contains("not signed in")
    }
}
