import Foundation
import UsageCore

/// usage-bar-snapshot: one fresh poll printed as one Bar Snapshot, for a
/// person or program on this Mac to read. It reads the same settings file
/// the app reads (`~/.config/usage-bar/config.json`) and polls once with
/// it; it prints nothing secret, and it does not write the Snapshot file,
/// whose one writer is the app.
///
/// An optional argument names a different settings file, for a test or a
/// run that keeps its settings elsewhere; with no argument the app's own
/// file is read, exactly as the app reads it.
let configURL = CommandLine.arguments.dropFirst().first
    .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    ?? Config.defaultPath

let config = Config.load(from: configURL)
let poll = await Refresh.poll(config: config)
let built = SnapshotBuilder.build(config: config, poll: poll, now: Date())

do {
    FileHandle.standardOutput.write(try built.encodedData())
} catch {
    FileHandle.standardError.write(
        Data("usage-bar-snapshot: \(error.localizedDescription)\n".utf8)
    )
    exit(1)
}
