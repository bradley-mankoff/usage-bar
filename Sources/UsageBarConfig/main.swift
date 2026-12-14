import Foundation
import BarSnapshot
import UsageCore

/// usage-bar-config: usage-bar's settings as bar-config/1, for a person or
/// program on this Mac to read and change. `get` prints the four settings
/// fields with their limits; `set` reads any subset of values on standard
/// input, checks them, rewrites the settings file atomically and prints
/// the new document — or refuses with one plain sentence naming the field
/// and changes nothing. All of that checking, writing and exiting is
/// bar-kit's config command entry point.
///
/// An optional argument after `get` or `set` names a different settings
/// file, for a test or a run that keeps its settings elsewhere; with none
/// the app's own file is read and rewritten
/// (`~/.config/usage-bar/config.json`).
let settingsFile = CommandLine.arguments.dropFirst().dropFirst().first
    .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    ?? Config.defaultPath

// Only `set` reads standard input. A caller such as Node's execFile can leave
// standard input open, and `get` must still print and exit without waiting for
// a byte that never comes.
let input = CommandLine.arguments.dropFirst().first == "set"
    ? FileHandle.standardInput.readDataToEndOfFile()
    : Data()
let outcome = SettingsConfigCommand.run(
    arguments: CommandLine.arguments,
    input: input,
    settingsFile: settingsFile,
    read: { Config.load(from: settingsFile).settingsDocument() },
    write: { document in
        try Config.settingsFileData(for: document, preservingUntouchedKeysFrom: settingsFile)
    }
)
FileHandle.standardOutput.write(outcome.output)
exit(outcome.status)
