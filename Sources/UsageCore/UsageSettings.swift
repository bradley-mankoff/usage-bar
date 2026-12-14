import Foundation
import BarSnapshot

extension Config {
    /// The most seconds between asking the providers a settings change may
    /// name: the settings window's refresh interval runs from one minute to
    /// one hour.
    public static let maximumRefreshSeconds = 3600

    /// This config as the bar-config/1 settings document `usage-bar-config
    /// get` prints: four fields — the providers shown, the Label's
    /// provider, the refresh interval and the link cards. The sign-in file
    /// path (`piAuthFile`) is deliberately not a field, so nothing typed in
    /// the settings window can point the bar at the wrong sign-ins and hide
    /// every account.
    public func settingsDocument() -> SettingsDocument {
        let choices = Provider.allCases.map {
            SettingsChoice(id: $0.rawValue, text: $0.title)
        }
        return SettingsDocument(
            source: "usage-bar",
            title: "Usage Bar Settings",
            fields: [
                SettingsField(
                    id: "providers", name: "Providers shown",
                    help: "The providers whose cards the menu shows, in order.",
                    group: "Providers", kind: .choices,
                    value: .choices(providers.map(\.rawValue)),
                    choices: choices
                ),
                SettingsField(
                    id: "labelProvider", name: "Provider in the Label",
                    help: "The provider whose figures make up the menu bar label.",
                    group: "Providers", kind: .choice,
                    value: .choice(menuBar.rawValue),
                    choices: choices
                ),
                SettingsField(
                    id: "refreshSeconds", name: "Refresh every",
                    help: "How often the bar asks the providers for fresh usage.",
                    group: "Usage", kind: .number,
                    value: .number(Double(min(max(refreshSeconds, Self.minimumRefreshSeconds),
                                               Self.maximumRefreshSeconds))),
                    min: Double(Self.minimumRefreshSeconds),
                    max: Double(Self.maximumRefreshSeconds),
                    // Whole seconds only: Config.load reads the interval
                    // as an Int, so a fractional value saved as typed
                    // would be used rounded and the printed document
                    // would not match the settings in force.
                    step: 1,
                    unit: "seconds"
                ),
                SettingsField(
                    id: "links", name: "Link cards",
                    help: "Extra cards after the provider cards, each a title and the address its button opens.",
                    group: "Link cards", kind: .entries,
                    value: .entries(links.map {
                        ["title": .text($0.title), "url": .text($0.url.absoluteString)]
                    }),
                    entryFields: [
                        // A non-blank title: Config.load drops links
                        // whose title is empty, so a blank one saved
                        // here would vanish from the next get and menu.
                        SettingsField(
                            id: "title", name: "Title", kind: .text, value: .text(""),
                            pattern: "\\S"
                        ),
                        SettingsField(
                            id: "url", name: "Address", kind: .text, value: .text(""),
                            pattern: Self.linkAddressPattern,
                            // The plain words a refusal speaks in place of the
                            // regular expression, which it never quotes.
                            patternText: Self.linkAddressWording
                        ),
                    ]
                ),
            ]
        )
    }

    /// The settings file's bytes for a checked settings document: the
    /// document's fields written under the keys this app has always read
    /// (`labelProvider` is the file's `menuBar`), over whatever the file at
    /// `url` already holds, so keys no field manages — the sign-in file
    /// path above all — are kept exactly as they were. A missing or
    /// unreadable file starts from no keys. bar-kit's config command
    /// writes these bytes atomically.
    public static func settingsFileData(
        for document: SettingsDocument, preservingUntouchedKeysFrom url: URL
    ) throws -> Data {
        try checkLinkAddresses(in: document)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }
        for field in document.fields {
            switch field.id {
            case "providers":
                if case .choices(let ids) = field.value { root["providers"] = ids }
            case "labelProvider":
                if let id = field.value.stringValue { root["menuBar"] = id }
            case "refreshSeconds":
                if case .number(let seconds) = field.value {
                    root["refreshSeconds"] = seconds == seconds.rounded()
                        ? Int(seconds) : seconds
                }
            case "links":
                if case .entries(let entries) = field.value {
                    root["links"] = entries.map { entry in
                        [
                            "title": entry["title"]?.stringValue ?? "",
                            "url": entry["url"]?.stringValue ?? "",
                        ]
                    }
                }
            default:
                break // A field this app does not write (there is none today) leaves the file as it was.
            }
        }
        return try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// What a link address must match: an http or https scheme, a host with no
    /// brackets except an IPv6 literal, no stray percent sign and no character a
    /// host cannot hold, then anything but whitespace. The pattern cannot say
    /// every address URL(string:) refuses, so `checkLinkAddresses` checks the rest.
    fileprivate static let linkAddressPattern =
        #"^https?://(?:\[[0-9A-Fa-f:.]*\]|[^\s/?#\[\]%"<>\\^`{|}]|%[0-9A-Fa-f]{2})+(?:[/?#]\S*)?$"#

    /// The plain words both refusals of a link address speak.
    fileprivate static let linkAddressWording = "must be an http or https address"

    /// Refuses, in one plain sentence naming the links field, any link whose
    /// address URL(string:) cannot read. Config.load drops such a link without
    /// a word, so it must never be saved; the pattern refuses most of them
    /// first, and this catches the rest, such as a colon that is not a port.
    private static func checkLinkAddresses(in document: SettingsDocument) throws {
        for field in document.fields where field.id == "links" {
            guard case .entries(let entries) = field.value else { continue }
            for entry in entries where URL(string: entry["url"]?.stringValue ?? "") == nil {
                throw SettingsRefusal(
                    field: "links",
                    text: "The setting \"links\" has an entry where \"url\" \(linkAddressWording)."
                )
            }
        }
    }
}

extension SettingsValue {
    /// The string a choice or text value carries: a choice is spelled
    /// `.choice` by a Bar that built the value and `.text` by a set input
    /// that sent it as a string, and both spellings mean the same string
    /// here — an id for `labelProvider`, the text itself for a link's
    /// title and address.
    fileprivate var stringValue: String? {
        switch self {
        case .choice(let string), .text(let string): return string
        default: return nil
        }
    }
}
