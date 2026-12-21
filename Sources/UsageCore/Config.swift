import Foundation

/// What the bar shows and where it reads from, loaded from
/// `~/.config/usage-bar/config.json` at launch. Every key is optional; a
/// missing file, an unreadable one or a malformed key falls back to the
/// default it would have had without a config file at all.
public struct Config: Equatable, Sendable {
    /// A usage source the bar can poll. The string values are the ones the
    /// config file uses.
    public enum Provider: String, CaseIterable, Sendable {
        case claude
        case openCodeGo = "opencode-go"
        case gemini
        case museCode = "muse"
        case codex
        case openRouter = "openrouter"
        case tokenHarbor = "tokenharbor"

        /// Everything the Snapshot builder draws a provider by, from the
        /// one lookup below: its card title, the windows its label reads,
        /// the Snapshot item id each of its windows maps to, and how its
        /// accounts are drawn. A provider is named in one case here, and
        /// `SnapshotBuilder` reads these facts instead of switching on the
        /// provider itself, so there is one switch on `Provider`.
        struct Facts {
            let title: String
            let menuBarWindowIDs: [String]
            /// Maps a window id as the provider reports it to the Snapshot
            /// item id the builder (and `five_hour`/`weekly` readers) use.
            let windowID: @Sendable (UsageWindow) -> String
            let accounts: Accounts

            /// How a provider's poll becomes accounts, and the fixed facts
            /// each kind carries: a subscription is one account with a
            /// fixed section id and pi logins; Codex is one account per
            /// seat, its section id and pi login made from the seat's
            /// login; OpenRouter and Token Harbor are one account per login,
            /// its section id and pi login the login's own name.
            enum Accounts {
                case subscription(
                    sectionID: String, piProviders: [String],
                    result: @Sendable (Poll) -> Result<SubscriptionUsage, Error>?
                )
                case codexSeats(sectionID: @Sendable (String) -> String)
                case credits(
                    subtitle: String,
                    result: @Sendable (Poll) -> [LoginPoll<OpenRouter.Credits>]
                )
                case tokenHarborLogins(result: @Sendable (Poll) -> [LoginPoll<SubscriptionUsage>])
            }
        }

        var facts: Facts {
            switch self {
            case .claude:
                return Facts(
                    title: "Claude",
                    menuBarWindowIDs: Claude.menuBarWindowIDs,
                    windowID: { $0.id == "seven_day" ? "weekly" : $0.id },
                    accounts: .subscription(
                        sectionID: "claude",
                        piProviders: ["anthropic", "claude-bridge"],
                        result: { $0.claude }
                    )
                )
            case .openCodeGo:
                return Facts(
                    title: "OpenCode Go",
                    menuBarWindowIDs: OpenCodeGo.menuBarWindowIDs,
                    windowID: { $0.id == "rolling" ? "five_hour" : $0.id },
                    accounts: .subscription(
                        sectionID: "opencode-go",
                        piProviders: ["opencode-go"],
                        result: { $0.openCodeGo }
                    )
                )
            case .gemini:
                return Facts(
                    title: "Gemini",
                    menuBarWindowIDs: Gemini.menuBarWindowIDs,
                    windowID: { $0.id },
                    accounts: .subscription(
                        sectionID: "gemini",
                        piProviders: ["antigravity"],
                        result: { $0.gemini }
                    )
                )
            case .museCode:
                return Facts(
                    title: "Muse Code",
                    menuBarWindowIDs: MuseCode.menuBarWindowIDs,
                    windowID: { $0.id },
                    accounts: .subscription(
                        sectionID: "muse",
                        piProviders: ["muse-sdk"],
                        result: { $0.museCode }
                    )
                )
            case .codex:
                return Facts(
                    title: "Codex",
                    menuBarWindowIDs: Codex.menuBarWindowIDs,
                    windowID: { Self.codexWindowID($0) },
                    accounts: .codexSeats(sectionID: { "codex:\($0)" })
                )
            case .openRouter:
                return Facts(
                    title: "OpenRouter",
                    menuBarWindowIDs: [OpenRouter.balanceWindowID],
                    windowID: { $0.id },
                    accounts: .credits(
                        subtitle: "credits",
                        result: { $0.openRouter }
                    )
                )
            case .tokenHarbor:
                return Facts(
                    title: "Token Harbor",
                    menuBarWindowIDs: TokenHarbor.menuBarWindowIDs,
                    windowID: { $0.id },
                    accounts: .tokenHarborLogins(result: { $0.tokenHarbor })
                )
            }
        }

        /// Every Codex seat's five-hour window is its primary window and
        /// its weekly window its secondary; any other window keeps the
        /// provider's own key, without the `openai-codex:` prefix `parse`
        /// puts on it.
        private static func codexWindowID(_ window: UsageWindow) -> String {
            switch window.id {
            case "openai-codex:primary_window": return "five_hour"
            case "openai-codex:secondary_window": return "weekly"
            default: return window.id.replacingOccurrences(of: "openai-codex:", with: "")
            }
        }

        /// The heading of the provider's card in the dropdown.
        public var title: String { facts.title }

        /// The windows `MenuBarLabel` makes the bar text from, in display
        /// order. Each provider names its own, next to the parser that emits
        /// them, so a renamed window cannot drift from the bar text.
        public var menuBarWindowIDs: [String] { facts.menuBarWindowIDs }
    }

    /// A card that only opens a URL; it has no usage to poll.
    public struct Link: Equatable, Sendable {
        public var title: String
        public var url: URL

        public init(title: String, url: URL) {
            self.title = title
            self.url = url
        }
    }

    /// Every provider, in the order the bar has always shown them. A
    /// config's `providers` names its order first; a provider it leaves out
    /// follows in this order.
    public static let defaultProviders: [Provider] = Provider.allCases

    /// The fewest seconds between asking the providers: the Snapshot file
    /// is read by the status page and pi's footer, so its numbers are no
    /// more than about a minute old, and the providers are never asked
    /// more often than that.
    public static let minimumRefreshSeconds = 60

    /// The most seconds between asking the providers: the settings window's
    /// refresh interval runs from one minute to one hour, so the bar never
    /// holds a longer one.
    public static let maximumRefreshSeconds = 3600

    /// The one place the interval is kept between `minimumRefreshSeconds` and
    /// `maximumRefreshSeconds`. `init` and `load` both pass their value through
    /// it, so the app, `usage-bar-config get` and `set` all read the same number.
    private static func clampedRefreshSeconds(_ seconds: Int) -> Int {
        min(max(seconds, minimumRefreshSeconds), maximumRefreshSeconds)
    }

    public static var defaultPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/usage-bar/config.json")
    }

    public static var `default`: Config {
        Config(
            providers: defaultProviders,
            hidden: [],
            menuBar: .claude,
            piAuthFile: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".pi/agent/auth.json"),
            refreshSeconds: minimumRefreshSeconds,
            links: []
        )
    }

    /// The order named for the providers' cards. A provider it does not
    /// name still shows, after the named ones, in the default order.
    public var providers: [Provider]
    /// Providers never polled or shown, even when `providers` names them;
    /// their credentials are never read. Wins over `providers`.
    public var hidden: [Provider]

    /// The providers the bar polls and draws, in card order: `providers`
    /// first, in its order and without repeats, then every other supported
    /// provider in the default order, leaving out `hidden`.
    public var shownProviders: [Provider] {
        var shown: [Provider] = []
        for provider in providers + Self.defaultProviders
        where !hidden.contains(provider) && !shown.contains(provider) {
            shown.append(provider)
        }
        return shown
    }

    /// The provider whose first two windows make up the menu bar text.
    public var menuBar: Provider
    /// pi's auth.json: the OAuth tokens and API keys for pi's providers.
    public var piAuthFile: URL
    /// How often every configured provider is polled, in seconds: from 60 to
    /// 3600. The Snapshot file is read by the status page and pi's footer, so
    /// its numbers are no more than about a minute old, and the providers are
    /// never asked more often than that.
    public var refreshSeconds: Int
    /// Extra cards after the provider cards, each a title and the URL its
    /// open button opens.
    public var links: [Link]

    public init(
        providers: [Provider], hidden: [Provider] = [], menuBar: Provider, piAuthFile: URL,
        refreshSeconds: Int, links: [Link]
    ) {
        self.providers = providers
        self.hidden = hidden
        self.menuBar = menuBar
        self.piAuthFile = piAuthFile
        self.refreshSeconds = Self.clampedRefreshSeconds(refreshSeconds)
        self.links = links
    }

    /// Reads the config file at `url`, falling back to `default` key by key.
    /// Unknown provider names are dropped; an empty `providers` list means no
    /// particular order, not no provider cards.
    public static func load(from url: URL = defaultPath) -> Config {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .default }

        var config = Config.default
        if let names = root["providers"] as? [String] {
            config.providers = names.compactMap(Provider.init(rawValue:))
        }
        if let names = root["hidden"] as? [String] {
            config.hidden = names.compactMap(Provider.init(rawValue:))
        }
        if let name = root["menuBar"] as? String, let provider = Provider(rawValue: name) {
            config.menuBar = provider
        }
        if let path = root["piAuthFile"] as? String, !path.isEmpty {
            config.piAuthFile = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        if let seconds = (root["refreshSeconds"] as? NSNumber)?.intValue {
            config.refreshSeconds = Self.clampedRefreshSeconds(seconds)
        }
        if let entries = root["links"] as? [[String: Any]] {
            config.links = entries.compactMap { entry in
                guard let title = entry["title"] as? String, !title.isEmpty,
                      let text = entry["url"] as? String,
                      let url = URL(string: text)
                else { return nil }
                return Link(title: title, url: url)
            }
        }
        return config
    }
}
