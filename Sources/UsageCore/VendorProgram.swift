import Foundation
import Darwin

/// One bounded run of a vendor's own program: the runner the Gemini and
/// Muse Code providers share to ask a program installed on this Mac for
/// its usage (`agy usage --json`, `muse usage --json`), without either
/// provider reading that program's sign-in itself. The caller names where
/// the program may be found, the arguments it takes, the environment
/// additions for the run and how long it may take; the output and the
/// exit code come back for the caller to read as it understands them.
///
/// The run is bounded the same way for every caller: standard input is
/// the null device (closed), the working folder is a private temporary
/// folder removed afterwards, each output stream is capped, and a run
/// past its timeout is stopped. No program at any candidate, a folder
/// that cannot be made, a timeout and output over the cap are the
/// failures; what a nonzero exit means is the caller's own reading.
enum VendorProgram {
    /// The most output read from one run, on each stream.
    static let maximumOutputBytes = 1024 * 1024

    /// What one run printed and how it ended.
    struct Output {
        let stdout: Data
        let stderr: Data
        let exitCode: Int32

        /// Everything the run printed, on either stream, as one text:
        /// a failed program may complain on standard output, standard
        /// error, or both, and the caller reads the complaint whole.
        var combinedText: String {
            var both = stdout
            both.append(stderr)
            return String(decoding: both, as: UTF8.self)
        }
    }

    enum Failure: Error {
        case noProgram
        case couldNotCreateWorkingFolder
        case timedOut
        case outputTooLarge

        /// This failed run as a usage error in the caller's words: no
        /// program is that caller's missing sign-in, a folder that could
        /// not be made or output over the cap is a response that cannot
        /// be read, and a timeout is a timeout. Both vendor providers
        /// read a failed run this way, so the switch lives here once
        /// rather than in each provider.
        func usageError(what: String, noProgram: String) -> UsageError {
            switch self {
            case .noProgram:
                return .missingCredential(noProgram)
            case .couldNotCreateWorkingFolder, .outputTooLarge:
                return .badResponse(what)
            case .timedOut:
                return .timedOut(what)
            }
        }
    }

    /// Runs the first executable among `candidates` once with
    /// `arguments`, every addition in `environmentAdditions` set however
    /// the caller ran the bar, and a private temporary working folder,
    /// waiting at most `timeout` and reading at most
    /// `maximumOutputBytes` from the program.
    static func run(
        candidates: [URL],
        arguments: [String],
        environmentAdditions: [String: String],
        timeout: TimeInterval
    ) async throws -> Output {
        guard let executable = candidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }) else {
            throw Failure.noProgram
        }
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-bar-vendor-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: workingDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.couldNotCreateWorkingFolder
        }
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        return try await Task.detached(priority: .userInitiated) {
            try run(
                executable: executable, arguments: arguments,
                environmentAdditions: environmentAdditions,
                workingDirectory: workingDirectory, timeout: timeout)
        }.value
    }

    /// Runs the program once and waits for it: standard input is the null
    /// device (closed) and the working folder is the caller's private
    /// temporary folder. A run past `timeout`, or printing more than
    /// `maximumOutputBytes` on standard output, is stopped.
    private static func run(
        executable: URL, arguments: [String], environmentAdditions: [String: String],
        workingDirectory: URL, timeout: TimeInterval
    ) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        for (name, value) in environmentAdditions {
            environment[name] = value
        }
        process.environment = environment
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdout = CappedOutput(capacity: maximumOutputBytes)
        let stderr = CappedOutput(capacity: maximumOutputBytes)
        let stdoutDone = DispatchSemaphore(value: 0)
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            stdout.read(from: stdoutPipe.fileHandleForReading)
            stdoutDone.signal()
        }
        DispatchQueue.global().async {
            stderr.read(from: stderrPipe.fileHandleForReading)
            stderrDone.signal()
        }

        do { try process.run() } catch {
            throw Failure.noProgram
        }
        var timedOut = false
        var tooLarge = false
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if stdout.exceeded {
                tooLarge = true
                stop(process)
                break
            }
            if Date() >= deadline {
                timedOut = true
                stop(process)
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        process.waitUntilExit()
        _ = stdoutDone.wait(timeout: .now() + 2)
        _ = stderrDone.wait(timeout: .now() + 2)
        if timedOut { throw Failure.timedOut }
        if tooLarge || stdout.exceeded { throw Failure.outputTooLarge }
        let exitCode: Int32 = process.terminationReason == .exit ? process.terminationStatus : 1
        return Output(stdout: stdout.data, stderr: stderr.data, exitCode: exitCode)
    }

    /// Stops a run that is out of time or out of room: terminate first,
    /// then kill what ignores it, so no program outlives the bar's patience.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let graceDeadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < graceDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Output gathered from one pipe, keeping at most `capacity` bytes
    /// and noting when more arrived than that.
    private final class CappedOutput: @unchecked Sendable {
        private let lock = NSLock()
        private let capacity: Int
        private var stored = Data()
        private var overflow = false

        init(capacity: Int) {
            self.capacity = capacity
        }

        var data: Data {
            lock.lock(); defer { lock.unlock() }
            return stored
        }

        var exceeded: Bool {
            lock.lock(); defer { lock.unlock() }
            return overflow
        }

        func read(from handle: FileHandle) {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                lock.lock()
                let room = capacity - stored.count
                if chunk.count > room {
                    overflow = true
                    if room > 0 { stored.append(chunk.prefix(room)) }
                } else {
                    stored.append(chunk)
                }
                lock.unlock()
            }
        }
    }
}
