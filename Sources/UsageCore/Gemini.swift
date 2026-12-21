import Foundation

/// Gemini plan limits, read only by running Google's own `agy usage --json`
/// as a bounded subprocess through the shared `VendorProgram` runner.
/// usage-bar never reads the Google sign-in (Keychain item or any file agy
/// keeps) and never calls a Google address itself: agy owns its credential,
/// exactly as when it is run by hand.
public enum Gemini {
    /// How long one agy run may take before it is stopped.
    static let usageTimeout: TimeInterval = 90

    /// Where agy is found on this Mac: Google's installer puts it in
    /// `~/.local/bin`, Homebrew in `/opt/homebrew/bin`, in that order;
    /// never the shell's PATH, which the login job does not have.
    static var liveAgyCandidates: [URL] {
        [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
        ]
    }

    /// One window shown: its Snapshot id, its card label, and the
    /// `window` values agy may spell it by.
    private struct WindowSpec {
        let id: String
        let label: String
        let spellings: [String]
    }

    /// The windows shown, in display order. The five-hour spelling is not
    /// yet seen in a captured output (the captured plan is weekly-only),
    /// so `five_hour` (which `five-hour` normalizes to) and `5h` are
    /// accepted and any other value is left out.
    private static let windows: [WindowSpec] = [
        WindowSpec(id: "five_hour", label: "5 Hour", spellings: ["five_hour", "5h"]),
        WindowSpec(id: "weekly", label: "Weekly", spellings: ["weekly"]),
    ]

    /// The two windows the menu bar shows, in display order: the five-hour
    /// then the weekly, like the other plans'. Derived from `windows`,
    /// next to the parser that emits them, so a renamed window cannot
    /// drift from the bar text.
    static let menuBarWindowIDs = windows.prefix(2).map(\.id)

    /// Runs `agy usage --json` once through the shared vendor-program
    /// runner (closed standard input, auto-update off, a private
    /// temporary working folder, the timeout above and the runner's
    /// output cap), and parses what it prints. No agy at any candidate
    /// path is a missing sign-in.
    static func fetch(credentials: Credentials) async throws -> SubscriptionUsage {
        let result: VendorProgram.Output
        do {
            result = try await VendorProgram.run(
                candidates: credentials.agyExecutableCandidates,
                arguments: ["usage", "--json"],
                environmentAdditions: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
                timeout: credentials.agyUsageTimeout)
        } catch let error as VendorProgram.Failure {
            throw error.usageError(what: "Gemini usage", noProgram: "no agy program")
        }
        guard result.exitCode == 0 else {
            throw unusable(result.combinedText)
        }
        return try parse(result.stdout)
    }

    /// One `agy usage --json` output as the Gemini plan's usage, in the
    /// shape the captured fixture shows. Only the model group Google
    /// names for Gemini models is read; every other group is ignored.
    /// A bucket's used fraction is one minus its `remaining_fraction`
    /// (read as a number: agy sends integers too). An absent, unknown
    /// or disabled bucket is left out rather than shown as 0 percent,
    /// and a reset time at the Unix epoch means no reset time. The
    /// plan name is kept only when agy reports one.
    ///
    /// Missing sign-in (signed out, an API-key sign-in, a too-old agy, or
    /// no Gemini group) throws `missingCredential`, which the poller
    /// hides; output that cannot be read throws `badResponse`.
    public static func parse(_ data: Data) throws -> SubscriptionUsage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw unusable(String(decoding: data, as: UTF8.self)) }
        if let status = root["status"] as? String, status.uppercased() != "SUCCESS" {
            throw unusable(String(decoding: data, as: UTF8.self))
        }
        guard let groups = groups(in: root) else {
            throw UsageError.badResponse("Gemini usage")
        }
        guard let group = groups.first(where: isGeminiGroup) else {
            throw UsageError.missingCredential("no Gemini group in agy usage")
        }
        let buckets = group["buckets"] as? [[String: Any]] ?? []
        let windows = Self.windows.compactMap { wanted in
            buckets
                .first { bucket in spec(for: bucket)?.id == wanted.id }
                .flatMap { window(from: $0, spec: wanted) }
        }
        return SubscriptionUsage(
            name: "Gemini",
            plan: plan(in: root),
            windows: windows
        )
    }

    /// The groups in an agy usage output: under `command.data.groups`,
    /// the one place the captured output puts them.
    private static func groups(in root: [String: Any]) -> [[String: Any]]? {
        commandData(in: root)?["groups"] as? [[String: Any]]
    }

    /// The `command.data` object of an agy usage output, where the
    /// captured shape puts the groups.
    private static func commandData(in root: [String: Any]) -> [String: Any]? {
        (root["command"] as? [String: Any])?["data"] as? [String: Any]
    }

    /// Whether a model group is the group Google names for Gemini models
    /// ("Gemini Models" in the captured output), never another group
    /// such as "Claude and GPT Models".
    private static func isGeminiGroup(_ group: [String: Any]) -> Bool {
        let name = ((group["name"] as? String) ?? "")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name == "gemini" || name == "gemini models"
    }

    /// The window a bucket's `window` field names, by that field alone
    /// (never its id), or nil for a value nobody knows.
    private static func spec(for bucket: [String: Any]) -> WindowSpec? {
        guard let raw = (bucket["window"] as? String) else { return nil }
        let normalized = raw.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "- "))
            .joined(separator: "_")
        return windows.first { $0.spellings.contains(normalized) }
    }

    /// One bucket as a window, or nil when it is disabled or carries no
    /// usable remaining fraction, so it is left out instead of shown.
    private static func window(
        from bucket: [String: Any], spec: WindowSpec
    ) -> UsageWindow? {
        if (bucket["disabled"] as? Bool) == true { return nil }
        guard let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue
        else { return nil }
        return UsageWindow(
            id: spec.id,
            label: spec.label,
            usedFraction: min(max(1 - remaining, 0), 1),
            resetsAt: resetTime(in: bucket)
        )
    }

    /// A bucket's reset time: ISO 8601 text, with the Unix epoch —
    /// agy's sentinel for an untouched bucket — read as no reset time.
    private static func resetTime(in bucket: [String: Any]) -> Date? {
        guard let text = bucket["reset_time"] as? String,
              let date = parseISODate(text), date.timeIntervalSince1970 > 0
        else { return nil }
        return date
    }

    /// The plan name agy reports, if it reports one: a `plan_tier` at
    /// the root of the output, the one place read. The captured usage
    /// output reports none, so no other place or key is guessed at.
    private static func plan(in root: [String: Any]) -> String? {
        guard let value = root["plan_tier"] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return value
    }

    /// The error for agy output that cannot be used: no Gemini sign-in
    /// when the output says so, which hides the card, and a plain bad
    /// response otherwise.
    private static func unusable(_ text: String) -> UsageError {
        hidesCard(text)
            ? .missingCredential("agy reports no Gemini sign-in")
            : .badResponse("Gemini usage")
    }

    /// Output that means there is no Gemini sign-in to show: signed out,
    /// signed in with an API key (for which agy offers no usage command),
    /// or an agy too old to have the command. Anything else unreadable is
    /// a plain error, not a hidden card.
    private static func hidesCard(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return [
            "not signed in", "signed out", "sign in", "sign-in", "signin",
            "unauthenticated", "not authenticated", "authentication required",
            "api key", "api-key", "api_key", "apikey",
            "unknown flag", "unknown command", "no such command",
        ].contains { lowered.contains($0) }
    }
}
