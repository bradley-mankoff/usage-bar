import XCTest
import Foundation
import BarSnapshot
import UsageCore

/// The built `usage-bar-snapshot` program, run as the status page runs it:
/// one fresh poll, one Snapshot on standard output, nothing secret.
final class SnapshotProgramTests: XCTestCase {
    /// The test target depends on the program target, so SwiftPM builds the
    /// program beside this test bundle under `.build/debug`.
    private var builtProgram: URL {
        repoRoot.appendingPathComponent(".build/debug/usage-bar-snapshot")
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UsageCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testBuiltProgramWithEveryProviderHiddenPrintsAValidSnapshotWithNoAccountSections() throws {
        let folder = try temporaryFolder()
        let authFile = folder.appendingPathComponent("auth.json")
        try Data("{}".utf8).write(to: authFile)
        let configFile = folder.appendingPathComponent("config.json")
        // Every provider hidden, so the program reads no credential and runs
        // no provider program on this Mac; an empty providers list would show
        // them all.
        let everyProvider = Config.Provider.allCases
            .map { "\"\($0.rawValue)\"" }
            .joined(separator: ", ")
        try Data(#"{"providers": [], "hidden": [\#(everyProvider)], "piAuthFile": "\#(authFile.path)"}"#.utf8)
            .write(to: configFile)

        let output = try run(
            executable: builtProgram,
            arguments: [configFile.path],
            environment: [:]
        )

        let snapshot = try Snapshot.decode(output)
        XCTAssertEqual(snapshot.schema, "bar-snapshot/1")
        XCTAssertEqual(snapshot.source, "usage-bar")
        XCTAssertEqual(snapshot.title, "Usage")
        XCTAssertTrue(snapshot.sections.isEmpty)
        XCTAssertEqual(snapshot.label.text, "?")
    }

    // MARK: - Helpers

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-snapshot-program-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func run(
        executable: URL, arguments: [String], environment: [String: String]
    ) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertFalse(data.isEmpty)
        return data
    }
}
