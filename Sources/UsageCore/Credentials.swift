import Foundation

/// Where the bar reads credentials: a pi auth.json, the login Keychain, the
/// process environment and the shell command a key entry may name. It reads
/// only; keys and tokens are never logged, refreshed or written anywhere by
/// the bar.
///
/// The Keychain goes through `/usr/bin/security` rather than
/// `SecItemCopyMatching`: the Keychain allows the system `security` tool
/// silently, while a freshly rebuilt, ad-hoc-signed app would get a permission
/// prompt on every build.
struct Credentials: @unchecked Sendable {
    /// Every entry in the configured pi auth.json, keyed by provider name.
    let piAuth: [String: [String: Any]]
    /// The configured pi auth file, so a provider can read what pi keeps
    /// beside it (Token Harbor's model list, `models.json`).
    let piAuthFile: URL
    /// Where the Gemini provider may find Google's `agy` program, in
    /// search order; never the shell's PATH, which the login job does not
    /// have. A test puts its stand-in agy here.
    let agyExecutableCandidates: [URL]
    /// How long one `agy usage --json` run may take.
    let agyUsageTimeout: TimeInterval
    /// Where the Muse Code provider may find Meta's `muse` program, in
    /// search order; never the shell's PATH. A test puts its stand-in
    /// muse here.
    let museExecutableCandidates: [URL]
    /// How long one `muse usage --json` run may take.
    let museUsageTimeout: TimeInterval
    private let readKeychain: (String) -> String?
    private let readEnv: (String) -> String?
    private let readShell: (String) -> String?

    init(
        piAuth: [String: [String: Any]],
        piAuthFile: URL,
        keychain: @escaping (String) -> String?,
        env: @escaping (String) -> String?,
        shell: @escaping (String) -> String?,
        agyExecutableCandidates: [URL],
        agyUsageTimeout: TimeInterval,
        museExecutableCandidates: [URL],
        museUsageTimeout: TimeInterval
    ) {
        self.piAuth = piAuth
        self.piAuthFile = piAuthFile
        self.readKeychain = keychain
        self.readEnv = env
        self.readShell = shell
        self.agyExecutableCandidates = agyExecutableCandidates
        self.agyUsageTimeout = agyUsageTimeout
        self.museExecutableCandidates = museExecutableCandidates
        self.museUsageTimeout = museUsageTimeout
    }

    /// This Mac's credentials, from the config's pi auth file, the login
    /// Keychain, the environment and the shell a key command runs in. A test
    /// stands in for the Keychain, the environment and the shell so it can see
    /// which reads happen, and puts its stand-in agy among
    /// `agyExecutableCandidates` with a short `agyUsageTimeout` and its
    /// stand-in muse among `museExecutableCandidates` with a short
    /// `museUsageTimeout`. Gemini.swift and MuseCode.swift define the
    /// defaults for those settings. This
    /// method is the only place that names them as defaults: `init`
    /// requires every setting, so the defaults cannot be written twice.
    static func live(
        config: Config,
        keychain: @escaping (String) -> String? = Credentials.keychain,
        env: @escaping (String) -> String? = { ProcessInfo.processInfo.environment[$0] },
        shell: @escaping (String) -> String? = Credentials.shell,
        agyExecutableCandidates: [URL] = Gemini.liveAgyCandidates,
        agyUsageTimeout: TimeInterval = Gemini.usageTimeout,
        museExecutableCandidates: [URL] = MuseCode.liveMuseCandidates,
        museUsageTimeout: TimeInterval = MuseCode.usageTimeout
    ) -> Credentials {
        Credentials(
            piAuth: piAuth(at: config.piAuthFile), piAuthFile: config.piAuthFile,
            keychain: keychain, env: env, shell: shell,
            agyExecutableCandidates: agyExecutableCandidates,
            agyUsageTimeout: agyUsageTimeout,
            museExecutableCandidates: museExecutableCandidates,
            museUsageTimeout: museUsageTimeout
        )
    }

    /// Every entry in a pi auth.json. pi refreshes its OAuth entries whenever
    /// it uses them; the bar only reads.
    static func piAuth(at url: URL) -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: url),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return auth.compactMapValues { $0 as? [String: Any] }
    }

    /// A generic-password item from the login Keychain.
    static func keychain(service: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service, "-w"]
        return run(proc)
    }

    /// One key command's trimmed standard output, or nil when it fails.
    /// The command is the text after a leading `!` in a model-list key
    /// entry, run by the shell exactly as pi runs it.
    static func shell(_ command: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", command]
        proc.standardInput = FileHandle.nullDevice
        return run(proc)
    }

    /// Runs `proc` and returns its trimmed standard output, or nil when it
    /// cannot start or exits nonzero. Standard error is discarded, so a
    /// command's own complaint never reaches the log.
    private static func run(_ proc: Process) -> String? {
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    func keychain(service: String) -> String? { readKeychain(service) }

    func shell(_ command: String) -> String? { readShell(command) }

    func env(_ name: String) -> String? {
        guard let value = readEnv(name), !value.isEmpty else { return nil }
        return value
    }

    /// The `key` of an api_key entry in pi's auth.json.
    func piApiKey(provider: String) -> String? {
        guard let key = piAuth[provider]?["key"] as? String, !key.isEmpty else { return nil }
        return key
    }
}
