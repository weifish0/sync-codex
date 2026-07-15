import Foundation

public struct ProcessResult: Sendable {
    public var stdout: Data
    public var stderr: Data
    public var exitCode: Int32
}

public enum ProcessRunnerError: Error, CustomStringConvertible {
    case launchFailed(String)
    case commandFailed(String, Int32, String)

    public var description: String {
        switch self {
        case .launchFailed(let message):
            return "failed to launch process: \(message)"
        case .commandFailed(let command, let code, let stderr):
            return "command failed (\(code)): \(command)\(stderr.isEmpty ? "" : "\n\(stderr)")"
        }
    }
}

public struct ProcessRunner {
    public init() {}

    public func run(executable: String, arguments: [String], check: Bool = true) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        process.waitUntilExit()

        let result = ProcessResult(
            stdout: stdout.fileHandleForReading.readDataToEndOfFile(),
            stderr: stderr.fileHandleForReading.readDataToEndOfFile(),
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
}

enum ShellEscaping {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

