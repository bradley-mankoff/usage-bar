import Foundation

/// One pi-chains usage reader answer (`pi-chains-usage/1`), decoded: every
/// login it found, with its windows or balance, its plan and account names,
/// its pi login names, and the state and reason of its last check. A Codex
/// seat may also carry `resetCredits` and `note`; both are optional, because
/// an installed reader may not report them yet.
public struct PiChainsAnswer: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public let id: String
        public let usedFraction: Double
        public let resetsAt: Date?
        public let checkedAt: Date?

        public init(id: String, usedFraction: Double, resetsAt: Date?, checkedAt: Date?) {
            self.id = id
            self.usedFraction = usedFraction
            self.resetsAt = resetsAt
            self.checkedAt = checkedAt
        }
    }

    public struct Balance: Equatable, Sendable {
        public let remaining: Double
        public let totalCredits: Double
        public let totalUsage: Double
        public let checkedAt: Date?

        public init(remaining: Double, totalCredits: Double, totalUsage: Double, checkedAt: Date?) {
            self.remaining = remaining
            self.totalCredits = totalCredits
            self.totalUsage = totalUsage
            self.checkedAt = checkedAt
        }

        public var usedFraction: Double? {
            guard totalCredits > 0 else { return nil }
            return min(max(totalUsage / totalCredits, 0), 1)
        }
    }

    public struct Check: Equatable, Sendable {
        public let state: String
        public let checkedAt: Date?
        public let reason: String?

        public init(state: String, checkedAt: Date?, reason: String?) {
            self.state = state
            self.checkedAt = checkedAt
            self.reason = reason
        }
    }

    public struct Login: Equatable, Sendable {
        public let id: String
        public let provider: String
        public let piLogins: [String]
        public let plan: String?
        public let accountName: String?
        public let windows: [Window]
        public let balance: Balance?
        public let check: Check
        public let resetCredits: [ResetCredit]
        public let note: String?

        public init(
            id: String, provider: String, piLogins: [String], plan: String?,
            accountName: String?, windows: [Window], balance: Balance?,
            check: Check, resetCredits: [ResetCredit] = [], note: String? = nil
        ) {
            self.id = id
            self.provider = provider
            self.piLogins = piLogins
            self.plan = plan
            self.accountName = accountName
            self.windows = windows
            self.balance = balance
            self.check = check
            self.resetCredits = resetCredits
            self.note = note
        }

        /// The pi login name naming this login's section where a provider
        /// has one login per pi name: its first pi login, else the part of
        /// its reader id after the colon.
        var piLoginName: String {
            piLogins.first ?? id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id
        }
    }

    public let checkedAt: Date?
    public let logins: [Login]

    public init(checkedAt: Date?, logins: [Login]) {
        self.checkedAt = checkedAt
        self.logins = logins
    }

    /// One reader answer as decoded logins. Anything that is not a
    /// `pi-chains-usage/1` document with a logins list is a bad answer;
    /// a login entry without an id and provider is skipped, and fields
    /// this version does not know are ignored, so a newer reader's
    /// answer still draws the logins this bar knows.
    static func decode(_ data: Data) throws -> PiChainsAnswer {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["schema"] as? String == "pi-chains-usage/1",
              let entries = root["logins"] as? [[String: Any]]
        else { throw PiChainsReaderError.badAnswer }
        return PiChainsAnswer(
            checkedAt: parseISODate(root["checkedAt"] as? String),
            logins: entries.compactMap(login(from:))
        )
    }

    private static func login(from entry: [String: Any]) -> Login? {
        guard let id = entry["id"] as? String, !id.isEmpty,
              let provider = entry["provider"] as? String, !provider.isEmpty
        else { return nil }
        let windows = (entry["windows"] as? [[String: Any]] ?? []).compactMap { window -> Window? in
            guard let id = window["id"] as? String,
                  let percent = (window["percentUsed"] as? NSNumber)?.doubleValue
            else { return nil }
            return Window(
                id: id, usedFraction: percent / 100,
                resetsAt: parseISODate(window["resetsAt"] as? String),
                checkedAt: parseISODate(window["checkedAt"] as? String)
            )
        }
        var balance: Balance?
        if let raw = entry["balance"] as? [String: Any],
           let remaining = (raw["remaining"] as? NSNumber)?.doubleValue,
           let totalCredits = (raw["totalCredits"] as? NSNumber)?.doubleValue,
           let totalUsage = (raw["totalUsage"] as? NSNumber)?.doubleValue {
            balance = Balance(
                remaining: remaining, totalCredits: totalCredits, totalUsage: totalUsage,
                checkedAt: parseISODate(raw["checkedAt"] as? String)
            )
        }
        let rawCheck = entry["check"] as? [String: Any] ?? [:]
        let resetCredits = (entry["resetCredits"] as? [[String: Any]] ?? []).map { credit in
            ResetCredit(
                title: credit["title"] as? String ?? "Reset",
                expiresAt: parseISODate(credit["expiresAt"] as? String)
            )
        }
        return Login(
            id: id, provider: provider,
            piLogins: entry["piLogins"] as? [String] ?? [],
            plan: entry["plan"] as? String,
            accountName: entry["accountName"] as? String,
            windows: windows, balance: balance,
            check: Check(
                state: rawCheck["state"] as? String ?? "failed",
                checkedAt: parseISODate(rawCheck["checkedAt"] as? String),
                reason: rawCheck["reason"] as? String
            ),
            resetCredits: resetCredits,
            note: entry["note"] as? String
        )
    }
}

/// Why the reader's numbers could not be had in one ask. What the reader
/// printed is never part of it: its output may name private things, so no
/// case carries any of it.
public enum PiChainsReaderError: Error, Equatable, Sendable {
    /// No pi-chains at all in the sign-in file's folder.
    case missingPiChains
    case missingNode
    /// pi-chains is there, but the installed reader is too old: its
    /// folder lacks the usage reader, or it refuses `--except`.
    case needsUpdating
    case timedOut
    case couldNotRun
    case badAnswer

    /// The heading of the Snapshot's pi-chains notice: plainly missing
    /// when pi-chains is not installed, the topic otherwise.
    public var snapshotTitle: String {
        switch self {
        case .missingPiChains: return "pi-chains is missing"
        default: return "pi-chains"
        }
    }

    /// The one plain sentence the Snapshot's pi-chains notice speaks
    /// for this case, and what to do about it where there is something
    /// to do. Never anything the reader printed.
    public var snapshotText: String {
        switch self {
        case .missingPiChains:
            return "pi install git:github.com/bradley-mankoff/pi-chains"
        case .missingNode:
            return "Node is missing, so pi-chains cannot be run"
        case .needsUpdating:
            return "pi-chains needs updating, so usage-bar cannot use its usage reader. Run pi update git:github.com/bradley-mankoff/pi-chains"
        case .timedOut:
            return "pi-chains took too long to answer"
        case .couldNotRun:
            return "usage-bar could not get its numbers from pi-chains"
        case .badAnswer:
            return "The answer from pi-chains could not be read"
        }
    }
}

extension PiChainsReaderError: LocalizedError {
    public var errorDescription: String? { snapshotText }
}

/// Runs pi-chains' usage reader (`pi-chains-usage.mjs --json`) once and
/// decodes its answer: the one way the app and `usage-bar-snapshot` get
/// their numbers. The reader is the one inside the folder holding the
/// configured sign-in file, run with that folder as `--agent-dir`, always
/// for every login and never by name; each hidden provider is passed as
/// one `--except`, and `--refresh` only when the menu's Refresh button
/// asks. Node is found in fixed places, never the shell's PATH, which a
/// login job does not have. The run goes through the shared bounded
/// `VendorProgram` runner with a 60-second limit.
public struct PiChainsReader: Sendable {
    public var nodeCandidates: [URL]
    public var timeout: TimeInterval

    public init(nodeCandidates: [URL] = PiChainsReader.liveNodeCandidates, timeout: TimeInterval = 60) {
        self.nodeCandidates = nodeCandidates
        self.timeout = timeout
    }

    /// Where Node is found on this Mac, in search order.
    public static var liveNodeCandidates: [URL] {
        [
            URL(fileURLWithPath: "/opt/homebrew/bin/node"),
            URL(fileURLWithPath: "/usr/local/bin/node"),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/bin/node"),
        ]
    }

    /// The pi folder holding the configured sign-in file: where the
    /// reader is found and what `--agent-dir` names.
    static func agentFolder(config: Config) -> URL {
        config.piAuthFile.deletingLastPathComponent()
    }

    /// The installed pi-chains folder inside the sign-in file's folder:
    /// the one place pi-chains is looked for.
    static func piChainsFolder(config: Config) -> URL {
        agentFolder(config: config)
            .appendingPathComponent("git/github.com/bradley-mankoff/pi-chains")
    }

    /// The installed reader inside the sign-in file's folder.
    public func readerURL(config: Config) -> URL {
        Self.piChainsFolder(config: config)
            .appendingPathComponent("bin/pi-chains-usage.mjs")
    }

    /// The arguments one ask runs the reader with, the reader itself
    /// first: `--json` and `--agent-dir` always, one `--except` per
    /// hidden provider, `--refresh` only for the Refresh button's ask,
    /// and no login name.
    static func arguments(config: Config, refresh: Bool, readerURL: URL) -> [String] {
        var arguments = [
            readerURL.path, "--json", "--agent-dir", agentFolder(config: config).path,
        ]
        var seen: Set<String> = []
        for provider in config.hidden where seen.insert(provider.rawValue).inserted {
            arguments.append("--except")
            arguments.append(provider.rawValue)
        }
        if refresh { arguments.append("--refresh") }
        return arguments
    }

    /// One ask of the reader: the decoded answer, or why it could not be
    /// had. A login whose own check failed is data in a decoded answer,
    /// not a failure here; only a reader that cannot be run or cannot be
    /// read fails the ask.
    public func answer(config: Config, refresh: Bool) async -> Result<PiChainsAnswer, PiChainsReaderError> {
        let reader = readerURL(config: config)
        guard FileManager.default.fileExists(atPath: reader.path) else {
            // No pi-chains folder at all is a missing install; a folder
            // that is there without its usage reader is an old install
            // that needs updating.
            return .failure(
                FileManager.default.fileExists(atPath: Self.piChainsFolder(config: config).path)
                    ? .needsUpdating : .missingPiChains)
        }
        let arguments = Self.arguments(config: config, refresh: refresh, readerURL: reader)
        let output: VendorProgram.Output
        do {
            output = try await VendorProgram.run(
                candidates: nodeCandidates,
                arguments: arguments,
                environmentAdditions: [:],
                timeout: timeout)
        } catch let failure as VendorProgram.Failure {
            let mapped: PiChainsReaderError
            switch failure {
            case .noProgram: mapped = .missingNode
            case .timedOut: mapped = .timedOut
            case .couldNotCreateWorkingFolder, .outputTooLarge: mapped = .couldNotRun
            }
            return .failure(mapped)
        } catch {
            return .failure(.couldNotRun)
        }
        guard output.exitCode == 0 else {
            // The reader exits 2 for an argument it refuses and 1 for
            // other failures, such as a login file it cannot read. Only
            // a refusal of `--except` is an installed reader too old to
            // know the argument; every other nonzero exit, including
            // one stopped by a signal (which the runner reports as 1),
            // is the generic failure. What it printed is never read
            // for this, let alone shown.
            return .failure(
                arguments.contains("--except") && output.exitCode == 2
                    ? .needsUpdating : .couldNotRun)
        }
        do {
            return .success(try PiChainsAnswer.decode(output.stdout))
        } catch {
            return .failure(.badAnswer)
        }
    }
}
