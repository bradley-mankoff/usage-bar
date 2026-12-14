import Foundation
import Darwin

/// Gemini plan limits, read only by running Google's own `agy usage --json`
/// as a bounded subprocess. usage-bar never reads the Google sign-in
/// (Keychain item or any file agy keeps) and never calls a Google address
/// itself: agy owns its credential, exactly as when it is run by hand.
public enum Gemini {
    /// The most output read from one agy run.
    static let maximumOutputBytes = 1024 * 1024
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

    /// Runs `agy usage --json` once, as a bounded subprocess in a private
    /// temporary working folder (closed standard input, auto-update off,
    /// the timeout and output cap above), and parses what it prints. No
    /// agy at any candidate path is a missing sign-in.
    static func fetch(credentials: Credentials) async throws -> SubscriptionUsage {
        guard let executable = credentials.agyExecutableCandidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }) else {
            throw UsageError.missingCredential("no agy program")
        }
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-agy-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: workingDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw UsageError.badResponse("Gemini usage")
        }
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        let timeout = credentials.agyUsageTimeout
        let result: AgyRun
        do {
            result = try await Task.detached(priority: .userInitiated) {
                try runAgy(executable: executable, workingDirectory: workingDirectory, timeout: timeout)
            }.value
        } catch let error as AgyRunError {
            switch error {
            case .timedOut: throw UsageError.timedOut("Gemini usage")
            case .outputTooLarge: throw UsageError.badResponse("Gemini usage")
            }
        }
        guard result.exitCode == 0 else {
            var combined = result.stdout
            combined.append(result.stderr)
            throw unusable(String(decoding: combined, as: UTF8.self))
        }
        return try parse(result.stdout)
    }

    /// What one agy run printed and how it ended.
    private struct AgyRun {
        let stdout: Data
        let stderr: Data
        let exitCode: Int32
    }

    private enum AgyRunError: Error {
        case timedOut
        case outputTooLarge
    }

    /// Runs agy once and waits for it: standard input is the null device
    /// (closed), the working folder is the caller's private temporary
    /// folder, and `AGY_CLI_DISABLE_AUTO_UPDATE=true` is set however the
    /// caller ran the bar. A run past `timeout`, or printing more than
    /// `maximumOutputBytes` on standard output, is stopped.
    private static func runAgy(
        executable: URL, workingDirectory: URL, timeout: TimeInterval
    ) throws -> AgyRun {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        process.environment = environment
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdout = CappedOutput(capacity: maximumOutputBytes)
        let stderr = CappedOutput(capacity: maximumOutputBytes)
        let stdoutDone = DispatchSemaphore(value: 0)
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            stdout.read(from: stdoutPipe.fileHandleForReading)
            stdoutDone.signal()
        }
        DispatchQueue.global().async {
            stderr.read(from: stderrPipe.fileHandleForReading)
            stderrDone.signal()
        }

        do { try process.run() } catch {
            throw UsageError.missingCredential("no agy program")
        }
        var timedOut = false
        var tooLarge = false
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if stdout.exceeded {
                tooLarge = true
                stop(process)
                break
            }
            if Date() >= deadline {
                timedOut = true
                stop(process)
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        process.waitUntilExit()
        _ = stdoutDone.wait(timeout: .now() + 2)
        _ = stderrDone.wait(timeout: .now() + 2)
        if timedOut { throw AgyRunError.timedOut }
        if tooLarge || stdout.exceeded { throw AgyRunError.outputTooLarge }
        let exitCode: Int32 = process.terminationReason == .exit ? process.terminationStatus : 1
        return AgyRun(stdout: stdout.data, stderr: stderr.data, exitCode: exitCode)
    }

    /// Stops a run that is out of time or out of room: terminate first,
    /// then kill what ignores it, so no agy outlives the bar's patience.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let graceDeadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < graceDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Output gathered from one pipe, keeping at most `capacity` bytes
    /// and noting when more arrived than that.
    private final class CappedOutput: @unchecked Sendable {
        private let lock = NSLock()
        private let capacity: Int
        private var stored = Data()
        private var overflow = false

        init(capacity: Int) {
            self.capacity = capacity
        }

        var data: Data {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        var exceeded: Bool {
            lock.lock(); defer { lock.unlock() }
            return overflow
        }

        func read(from handle: FileHandle) {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                lock.lock()
                let room = capacity - stored.count
                if chunk.count > room {
                    overflow = true
                    if room > 0 { stored.append(chunk.prefix(room)) }
                } else {
                    stored.append(chunk)
                }
                lock.unlock()
            }
        }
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
    static func hidesCard(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return [
            "not signed in", "signed out", "sign in", "sign-in", "signin",
            "unauthenticated", "not authenticated", "authentication required",
            "api key", "api-key", "api_key", "apikey",
            "unknown flag", "unknown command", "no such command",
        ].contains { lowered.contains($0) }
    }
}
