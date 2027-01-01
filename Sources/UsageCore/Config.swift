import Foundation

/// What the bar shows and where it reads from, loaded from
/// `~/.config/usage-bar/config.json` at launch. Every key is optional; a
/// missing file, an unreadable one or a malformed key falls back to the
/// default it would have had without a config file at all.
public struct Config: Equatable, Sendable {
    /// A usage source the bar can show. The string values are the ones the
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
        /// one lookup below: its card title and the windows its label
        /// reads, named by the reader's window ids (which are the Snapshot
        /// item ids). `windowID` maps a window id as an old poll reports
        /// it to that same Snapshot id, for the poll the demo still
        /// draws; the reader's ids need no mapping.
        struct Facts {
            let title: String
            let menuBarWindowIDs: [String]
            let windowID: @Sendable (UsageWindow) -> String
        }

        var facts: Facts {
            switch self {
            case .claude:
                return Facts(
                    title: "Claude",
                    menuBarWindowIDs: ["five_hour", "weekly"],
                    windowID: { $0.id == "seven_day" ? "weekly" : $0.id }
                )
            case .openCodeGo:
                return Facts(
                    title: "OpenCode Go",
                    menuBarWindowIDs: ["five_hour", "weekly"],
                    windowID: { $0.id == "rolling" ? "five_hour" : $0.id }
                )
            case .gemini:
                return Facts(
                    title: "Gemini",
                    menuBarWindowIDs: ["five_hour", "weekly"],
                    windowID: { $0.id }
                )
            case .museCode:
                return Facts(
                    title: "Muse Code",
                    menuBarWindowIDs: ["five_hour", "weekly"],
                    windowID: { $0.id }
                )
            case .codex:
                return Facts(
                    title: "Codex",
                    menuBarWindowIDs: ["five_hour", "weekly"],
                    windowID: { Self.codexWindowID($0) }
                )
            case .openRouter:
                return Facts(
                    title: "OpenRouter",
                    menuBarWindowIDs: [OpenRouter.balanceWindowID],
                    windowID: { $0.id }
                )
            case .tokenHarbor:
                return Facts(
                    title: "Token Harbor",
                    menuBarWindowIDs: [TokenHarbor.weeklyWindowID],
                    windowID: { $0.id }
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
    /// Providers never asked of the reader or shown, even when
    /// `providers` names them. Wins over `providers`.
    public var hidden: [Provider]

    /// The providers the bar draws, in card order: `providers`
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
    /// pi's auth.json. The bar reads no sign-in from it: the folder
    /// holding it is where pi-chains' reader is found and the folder
    /// passed to the reader as its agent dir.
    public var piAuthFile: URL
    /// How often the reader is asked, in seconds: from 60 to
    /// 3600. The Snapshot file is read by the status page and pi's footer, so
    /// its numbers are no more than about a minute old, and the reader is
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
