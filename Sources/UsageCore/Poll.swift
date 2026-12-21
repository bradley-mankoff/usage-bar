import Foundation

/// One pi login found by what it is, such as an OpenRouter key or a Token
/// Harbor address: the pi provider name that names its Snapshot section and
/// its `piProviders` entry, and the key pi keeps for it, read as pi reads
/// it. The key is never logged.
struct PiLogin: Equatable, Sendable {
    let name: String
    let key: String

    init(name: String, key: String) {
        self.name = name
        self.key = key
    }
}

/// One Codex seat's result in a poll, labeled by its login email.
public struct SeatPoll: Sendable {
    public var email: String
    /// The pi login name holding this seat, carried so the Snapshot can
    /// name the seat's section by it (`codex:<login>`).
    public var login: String
    public var result: Result<SubscriptionUsage, Error>?

    public init(email: String, login: String, result: Result<SubscriptionUsage, Error>? = nil) {
        self.email = email
        self.login = login
        self.result = result
    }
}

/// One login's result in a poll, labeled by its pi name: the name is the
/// Snapshot section's id and its `piProviders` entry.
public struct LoginPoll<Value: Sendable>: Sendable {
    public var login: String
    public var result: Result<Value, Error>?

    public init(login: String, result: Result<Value, Error>? = nil) {
        self.login = login
        self.result = result
    }
}

/// The results of one poll: one entry per card the bar can draw. A provider the
/// config hides is not polled at all. A login whose key is missing has no
/// entry, and one whose key is refused (401 or 403) or expired has a nil
/// result, so neither shows a card; another failure keeps its entry and shows
/// a red notice.
public struct Poll: Sendable {
    public var claude: Result<SubscriptionUsage, Error>?
    public var openCodeGo: Result<SubscriptionUsage, Error>?
    public var gemini: Result<SubscriptionUsage, Error>?
    public var museCode: Result<SubscriptionUsage, Error>?
    /// Every OpenRouter login found, in pi-name order, each with its own
    /// result; a refused key is nil for that login only.
    public var openRouter: [LoginPoll<OpenRouter.Credits>]
    /// Every Token Harbor login found, in pi-name order, each with its own
    /// result; a refused key is nil for that login only.
    public var tokenHarbor: [LoginPoll<SubscriptionUsage>]
    public var codexSeats: [SeatPoll]

    public init(
        claude: Result<SubscriptionUsage, Error>? = nil,
        openCodeGo: Result<SubscriptionUsage, Error>? = nil,
        gemini: Result<SubscriptionUsage, Error>? = nil,
        museCode: Result<SubscriptionUsage, Error>? = nil,
        openRouter: [LoginPoll<OpenRouter.Credits>] = [],
        tokenHarbor: [LoginPoll<SubscriptionUsage>] = [],
        codexSeats: [SeatPoll] = []
    ) {
        self.claude = claude
        self.openCodeGo = openCodeGo
        self.gemini = gemini
        self.museCode = museCode
        self.openRouter = openRouter
        self.tokenHarbor = tokenHarbor
        self.codexSeats = codexSeats
    }
}

/// Polls the providers the config shows, reading only their credentials.
public enum Poller {
    /// Polls this Mac's providers the way the app does.
    public static func poll(config: Config) async -> Poll {
        await poll(config: config, credentials: .live(config: config))
    }

    static func poll(config: Config, credentials: Credentials) async -> Poll {
        async let claude = optionalResult(.claude, in: config) {
            try await Claude.fetch(credentials: credentials)
        }
        async let go = optionalResult(.openCodeGo, in: config) {
            try await OpenCodeGo.fetch(credentials: credentials)
        }
        async let gemini = optionalResult(.gemini, in: config) {
            try await Gemini.fetch(credentials: credentials)
        }
        async let museCode = optionalResult(.museCode, in: config) {
            try await MuseCode.fetch(credentials: credentials)
        }
        async let credits = loginPoll(
            .openRouter, in: config,
            logins: { OpenRouter.logins(from: credentials) }
        ) { try await OpenRouter.fetch(key: $0) }
        async let harbor = loginPoll(
            .tokenHarbor, in: config,
            logins: { TokenHarbor.logins(from: credentials) }
        ) { try await TokenHarbor.fetch(key: $0) }

        var seats: [SeatPoll] = []
        if config.shownProviders.contains(.codex) {
            let logins = Codex.loadSeats(from: credentials)
            await withTaskGroup(of: SeatPoll.self) { group in
                for seat in logins {
                    group.addTask {
                        SeatPoll(
                            email: seat.email,
                            login: seat.login,
                            result: await capture { try await Codex.fetch(seat: seat) }
                        )
                    }
                }
                for await seat in group { seats.append(seat) }
            }
        }

        return Poll(
            claude: await claude,
            openCodeGo: await go,
            gemini: await gemini,
            museCode: await museCode,
            openRouter: await credits,
            tokenHarbor: await harbor,
            codexSeats: seats.sorted { $0.email < $1.email }
        )
    }

    /// Every login's result for one provider, or none when it is not shown.
    /// Each login is asked on its own; a refused key (401 or 403) is nil
    /// for that login only, through `capture`.
    private static func loginPoll<Value: Sendable>(
        _ provider: Config.Provider, in config: Config,
        logins: () -> [PiLogin],
        fetch: @escaping @Sendable (String) async throws -> Value
    ) async -> [LoginPoll<Value>] {
        guard config.shownProviders.contains(provider) else { return [] }
        return await loginPolls(logins(), fetch: fetch)
    }

    /// Asks every login on its own and keeps the answers in pi-name order,
    /// the poll's card order, whatever order they arrive in.
    private static func loginPolls<Value: Sendable>(
        _ logins: [PiLogin],
        fetch: @escaping @Sendable (String) async throws -> Value
    ) async -> [LoginPoll<Value>] {
        await withTaskGroup(of: LoginPoll<Value>.self) { group in
            for login in logins {
                group.addTask {
                    LoginPoll(login: login.name, result: await capture {
                        try await fetch(login.key)
                    })
                }
            }
            var polls: [LoginPoll<Value>] = []
            for await poll in group { polls.append(poll) }
            return polls.sorted { $0.login < $1.login }
        }
    }

    /// Nil when the provider is hidden from the shown providers, so it is
    /// never fetched and its credentials are never read.
    private static func optionalResult<T>(
        _ provider: Config.Provider, in config: Config,
        _ body: @escaping @Sendable () async throws -> T
    ) async -> Result<T, Error>? {
        guard config.shownProviders.contains(provider) else { return nil }
        return await capture(body)
    }

    /// Not authed (no credential, expired sign-in, rejected token) hides the
    /// card; any other failure renders. So a dead seat vanishes instead of
    /// showing an error card.
    private static func capture<T>(
        _ body: @Sendable () async throws -> T
    ) async -> Result<T, Error>? {
        do { return .success(try await body()) } catch {
            if let usage = error as? UsageError {
                switch usage {
                case .missingCredential, .reauth: return nil
                case .http(let status, _) where status == 401 || status == 403: return nil
                default: break
                }
            }
            return .failure(error)
        }
    }
}
