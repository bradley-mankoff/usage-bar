import Foundation
import UsageCore

/// usage-bar-snapshot: one fresh reader answer printed as one Bar
/// Snapshot, for a person or program on this Mac to read. It reads the
/// same settings file the app reads (`~/.config/usage-bar/config.json`)
/// and asks pi-chains' reader once with it; it prints nothing secret,
/// and it does not write the Snapshot file, whose one writer is the app.
///
/// An optional argument names a different settings file, for a test or a
/// run that keeps its settings elsewhere; with no argument the app's own
/// file is read, exactly as the app reads it.
let configURL = CommandLine.arguments.dropFirst().first
    .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    ?? Config.defaultPath

let config = Config.load(from: configURL)
let result = await PiChainsReader().answer(config: config, refresh: false)
let built: UsageSnapshot
switch result {
case .success(let answer):
    built = SnapshotBuilder.build(config: config, answer: answer, readerError: nil, now: Date())
case .failure(let error):
    built = SnapshotBuilder.build(config: config, answer: nil, readerError: error, now: Date())
}

do {
    FileHandle.standardOutput.write(try built.encodedData())
} catch {
    FileHandle.standardError.write(
        Data("usage-bar-snapshot: \(error.localizedDescription)\n".utf8)
    )
    exit(1)
}
