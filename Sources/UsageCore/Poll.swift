import Foundation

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

/// One Token Harbor login's result in a poll, labeled by its pi name.
public struct TokenHarborPoll: Sendable {
    /// The pi provider name the login was found under, which names its
    /// Snapshot section and its `piProviders` entry.
    public var login: String
    public var result: Result<SubscriptionUsage, Error>?

    public init(login: String, result: Result<SubscriptionUsage, Error>? = nil) {
        self.login = login
        self.result = result
    }
}

/// The results of one poll: one entry per card the bar can draw. A provider the
/// config hides, or whose credential is missing or rejected, is nil.
public struct Poll: Sendable {
    public var claude: Result<SubscriptionUsage, Error>?
    public var openCodeGo: Result<SubscriptionUsage, Error>?
    public var gemini: Result<SubscriptionUsage, Error>?
    public var openRouter: Result<OpenRouter.Credits, Error>?
    /// The first Token Harbor login found, with its result. One card per
    /// login comes later in the Epic.
    public var tokenHarbor: TokenHarborPoll?
    public var codexSeats: [SeatPoll]

    public init(
        claude: Result<SubscriptionUsage, Error>? = nil,
        openCodeGo: Result<SubscriptionUsage, Error>? = nil,
        gemini: Result<SubscriptionUsage, Error>? = nil,
        openRouter: Result<OpenRouter.Credits, Error>? = nil,
        tokenHarbor: TokenHarborPoll? = nil,
        codexSeats: [SeatPoll] = []
    ) {
        self.claude = claude
        self.openCodeGo = openCodeGo
        self.gemini = gemini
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
        async let credits = optionalResult(.openRouter, in: config) {
            try await OpenRouter.fetch(credentials: credentials)
        }
        async let harbor = tokenHarborPoll(in: config, credentials: credentials)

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
            openRouter: await credits,
            tokenHarbor: await harbor,
            codexSeats: seats.sorted { $0.email < $1.email }
        )
    }

    /// The first Token Harbor login's result, or nil when the provider is
    /// not configured, no login is signed in, or its key is missing. A
    /// refused key (401 or 403) is nil too, through `capture`.
    private static func tokenHarborPoll(
        in config: Config, credentials: Credentials
    ) async -> TokenHarborPoll? {
        guard config.shownProviders.contains(.tokenHarbor),
              let login = TokenHarbor.firstLogin(from: credentials)
        else { return nil }
        return TokenHarborPoll(
            login: login.name,
            result: await capture {
                try await TokenHarbor.fetch(key: login.key)
            }
        )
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
