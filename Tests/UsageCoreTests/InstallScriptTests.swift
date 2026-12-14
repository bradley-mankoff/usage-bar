import XCTest
import Foundation

/// The installer seam: `install.sh` run in a temporary checkout, with Swift
/// and bar-kit's installer standing in, so the live Mac is never touched.
/// The stand-in bar-kit installer records the arguments it was given; the
/// stand-in Swift accepts only `package resolve`, which leaves bar-kit's
/// checkout where SwiftPM puts it.
final class InstallScriptTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UsageCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testInstallHandsTheAppAndBothCommandsToBarKitsSharedInstaller() throws {
        let run = try runInstall()

        XCTAssertEqual(run.installerArguments, [
            "UsageBar",
            "com.bradley-mankoff.usagebar",
            run.checkout.path,
            "--command", "usage-bar-snapshot",
            "--command", "usage-bar-config",
        ])
    }

    func testInstallCopiesNothingItselfSoTheSharedInstallerDoesAllOfIt() throws {
        let run = try runInstall()

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: run.home.path), [],
            "the commands and the app come from bar-kit's installer, not from install.sh"
        )
    }

    // MARK: - Helpers

    private struct InstallRun {
        /// The temporary Mac's home folder, which install.sh must leave empty.
        let home: URL
        /// The checkout install.sh ran in, whose path the installer is given.
        let checkout: URL
        /// The arguments the stand-in installer received, one per entry.
        let installerArguments: [String]
    }

    /// Runs a copy of install.sh in a fresh checkout and reports what
    /// happened. The stand-in installer writes its arguments to a record in
    /// the temporary root and nothing else.
    private func runInstall() throws -> InstallRun {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-install-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let checkout = root.appendingPathComponent("checkout")
        let bin = root.appendingPathComponent("bin")
        for folder in [home, checkout, bin] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("install.sh"),
            to: checkout.appendingPathComponent("install.sh")
        )
        let record = root.appendingPathComponent("installer-arguments.txt")
        let standInInstaller = root.appendingPathComponent("install-bar-stand-in.sh")
        try ("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(record.path)\"\n")
            .write(to: standInInstaller, atomically: true, encoding: .utf8)
        // `swift package resolve` leaves bar-kit's checkout in .build/checkouts,
        // as SwiftPM does; any other Swift command means install.sh built
        // something itself, which it must not do.
        try writeStub(
            at: bin.appendingPathComponent("swift"),
            """
            case "$*" in
              "package resolve")
                mkdir -p .build/checkouts/bar-kit/scripts
                cp "\(standInInstaller.path)" .build/checkouts/bar-kit/scripts/install-bar.sh
                ;;
              *) echo "unexpected swift invocation: $*" >&2; exit 1 ;;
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

        let recorded = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
        return InstallRun(
            home: home,
            checkout: checkout,
            installerArguments: recorded.split(separator: "\n").map(String.init)
        )
    }

    private func writeStub(at path: URL, _ body: String) throws {
        try ("#!/bin/sh\n\(body)\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: path.path
        )
    }
}
