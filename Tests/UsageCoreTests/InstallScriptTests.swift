import XCTest
import Foundation

/// The installer seam: `install.sh` run on a temporary Mac whose Swift
/// toolchain, codesign and launchd are stand-ins that record what install
/// asked of them, so the live Mac is never touched.
final class InstallScriptTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UsageCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testInstallCopiesUsageBarSnapshotToLocalBin() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-install-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let checkout = root.appendingPathComponent("checkout")
        let bin = root.appendingPathComponent("bin")
        for folder in [
            home.appendingPathComponent("Library/LaunchAgents"),
            checkout,
            bin,
        ] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        // A copy of the installer in a checkout of its own, so its build
        // lands in the temporary Mac and never in this repository.
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("install.sh"),
            to: checkout.appendingPathComponent("install.sh")
        )
        // Swift, as far as install can tell: a release build leaves both
        // products where SwiftPM's scratch path says.
        try writeStub(
            at: bin.appendingPathComponent("swift"),
            """
            mkdir -p .build/release
            printf 'app-stub\\n' > .build/release/UsageBar
            printf 'snapshot-stub\\n' > .build/release/usage-bar-snapshot
            printf 'config-stub\\n' > .build/release/usage-bar-config
            """
        )
        try writeStub(at: bin.appendingPathComponent("codesign"), "exit 0")
        // `launchctl print` failing is install's signal that no old job is
        // loaded, which breaks its wait loop at once.
        try writeStub(
            at: bin.appendingPathComponent("launchctl"),
            """
            case "$1" in
              print) exit 1 ;;
              *) exit 0 ;;
            esac
            """
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [checkout.appendingPathComponent("install.sh").path]
        process.environment = [
            "HOME": home.path,
            "PATH": "\(bin.path):/usr/bin:/bin",
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(
            process.terminationStatus, 0,
            String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )

        let installed = home.appendingPathComponent(".local/bin/usage-bar-snapshot")
        XCTAssertEqual(
            try String(contentsOf: installed, encoding: .utf8),
            "snapshot-stub\n"
        )
        let installedConfig = home.appendingPathComponent(".local/bin/usage-bar-config")
        XCTAssertEqual(
            try String(contentsOf: installedConfig, encoding: .utf8),
            "config-stub\n",
            "the installer also puts the settings program on PATH"
        )
    }

    private func writeStub(at path: URL, _ body: String) throws {
        try ("#!/bin/sh\n\(body)\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: path.path
        )
    }
}
