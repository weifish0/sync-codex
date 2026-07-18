import Foundation

public struct ProcessResult: Sendable {
    public var stdout: Data
    public var stderr: Data
    public var exitCode: Int32
}

public enum ProcessRunnerError: Error, CustomStringConvertible {
    case launchFailed(String)
    case commandFailed(String, Int32, String)
    case timedOut(String, TimeInterval)

    public var description: String {
        switch self {
        case .launchFailed(let message):
            return "failed to launch process: \(message)"
        case .commandFailed(let command, let code, let stderr):
            return "command failed (\(code)): \(command)\(stderr.isEmpty ? "" : "\n\(stderr)")"
        case .timedOut(let command, let seconds):
            return "command timed out after \(seconds) second(s): \(command)"
        }
    }
}

public struct ProcessRunner {
    public init() {}

    public func run(
        executable: String,
        arguments: [String],
        input: Data? = nil,
        check: Bool = true,
        timeout: TimeInterval? = nil
    ) throws -> ProcessResult {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let stdoutURL = temporaryDirectory.appendingPathComponent("stdout")
        let stderrURL = temporaryDirectory.appendingPathComponent("stderr")
        let stdinURL = temporaryDirectory.appendingPathComponent("stdin")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        try (input ?? Data()).write(to: stdinURL)

        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        let stdinHandle = try FileHandle(forReadingFrom: stdinURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            try? stdinHandle.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = stdinHandle
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        if let timeout {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning, Date() < deadline {
                Thread.sleep(forTimeInterval: min(0.025, max(0.001, timeout / 10)))
            }
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
                let command = ([executable] + arguments).joined(separator: " ")
                throw ProcessRunnerError.timedOut(command, timeout)
            }
        } else {
            process.waitUntilExit()
        }
        try stdoutHandle.synchronize()
        try stderrHandle.synchronize()

        let result = ProcessResult(
            stdout: try Data(contentsOf: stdoutURL),
            stderr: try Data(contentsOf: stderrURL),
            exitCode: process.terminationStatus
        )
        if check, result.exitCode != 0 {
            let command = ([executable] + arguments).joined(separator: " ")
            let message = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ProcessRunnerError.commandFailed(command, result.exitCode, message)
        }
        return result
    }

    public func runInteractive(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

enum ShellEscaping {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
