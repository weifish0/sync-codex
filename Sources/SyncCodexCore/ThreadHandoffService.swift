import Foundation

public struct CodexThreadForkResult: Codable, Equatable, Sendable {
    public var sourceThreadID: String
    public var destinationThreadID: String
    public var forkedFromThreadID: String
    public var workingDirectory: String
    public var persisted: Bool

    public init(
        sourceThreadID: String,
        destinationThreadID: String,
        forkedFromThreadID: String,
        workingDirectory: String,
        persisted: Bool
    ) {
        self.sourceThreadID = sourceThreadID
        self.destinationThreadID = destinationThreadID
        self.forkedFromThreadID = forkedFromThreadID
        self.workingDirectory = workingDirectory
        self.persisted = persisted
    }
}

public struct ThreadRolloutTransferService {
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func export(
        sourceFile: String,
        from device: DeviceConfiguration,
        baseURL: URL
    ) throws -> Data {
        switch device.kind {
        case .local:
            let url = try rolloutURL(path: sourceFile, baseURL: baseURL)
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw ProjectHandoffError.threadForkFailed("source rollout is not readable: \(url.path)")
            }
            return try Data(contentsOf: url)
        case .ssh:
            guard let host = device.host else {
                throw ConfigurationError.missingSSHHost(device.name)
            }
            let command = [
                device.executable,
                "handoff", "thread-export",
                "--source-file", sourceFile,
            ].map(ShellEscaping.quote).joined(separator: " ")
            return try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command]
            ).stdout
        }
    }

    private func rolloutURL(path: String, baseURL: URL) throws -> URL {
        guard path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else {
            throw ProjectHandoffError.threadForkFailed("rollout path must be absolute: \(path)")
        }
        return URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
    }
}

public struct CodexThreadForkService {
    private let fileManager: FileManager
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        fileManager: FileManager = .default,
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.fileManager = fileManager
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func fork(
        rolloutData: Data,
        sourceThreadID: String,
        targetDevice: DeviceConfiguration,
        workingDirectory: String,
        baseURL: URL,
        verifyPersistedSession: Bool = true
    ) throws -> CodexThreadForkResult {
        switch targetDevice.kind {
        case .local:
            return try forkLocal(
                rolloutData: rolloutData,
                sourceThreadID: sourceThreadID,
                targetDevice: targetDevice,
                workingDirectory: workingDirectory,
                baseURL: baseURL,
                verifyPersistedSession: verifyPersistedSession
            )
        case .ssh:
            guard let host = targetDevice.host else {
                throw ConfigurationError.missingSSHHost(targetDevice.name)
            }
            var parts = [
                targetDevice.executable,
                "handoff", "thread-fork",
                "--device", targetDevice.name,
                "--source-thread", sourceThreadID,
                "--cwd", workingDirectory,
                "--codex-home", targetDevice.codexHome,
                "--json",
            ]
            if let executable = targetDevice.codexExecutable {
                parts += ["--codex", executable]
            }
            if !verifyPersistedSession { parts.append("--skip-persisted-check") }
            let command = parts.map(ShellEscaping.quote).joined(separator: " ")
            let output = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command],
                input: rolloutData
            ).stdout
            guard let result = try? Serialization.decoder().decode(
                CodexThreadForkResult.self,
                from: output
            ) else {
                throw ProjectHandoffError.invalidRemoteOutput(targetDevice.name)
            }
            return try validate(result, sourceThreadID: sourceThreadID, cwd: workingDirectory)
        }
    }

    public func forkLocal(
        rolloutData: Data,
        sourceThreadID: String,
        targetDevice: DeviceConfiguration,
        workingDirectory: String,
        baseURL: URL,
        verifyPersistedSession: Bool = true
    ) throws -> CodexThreadForkResult {
        guard targetDevice.kind == .local else {
            throw ProjectHandoffError.threadForkFailed("internal thread-fork requires a local device")
        }
        guard workingDirectory.hasPrefix("/") || workingDirectory.hasPrefix("~/") else {
            throw ProjectHandoffError.threadForkFailed("target working directory must be absolute")
        }
        let cwd = URL.expandedFileURL(path: workingDirectory, relativeTo: baseURL).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: cwd.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProjectHandoffError.threadForkFailed("target working directory is missing: \(cwd.path)")
        }

        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try SecureFileSystem.createPrivateDirectory(at: temporary)
        defer { try? fileManager.removeItem(at: temporary) }
        let rollout = temporary.appendingPathComponent("source.jsonl")
        try SecureFileSystem.writePrivate(rolloutData, to: rollout)

        let initialize: [String: Any] = [
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": ["name": "sync-codex", "version": SyncCodexVersion.current],
                "capabilities": ["experimentalApi": true],
            ],
        ]
        let initialized: [String: Any] = ["method": "initialized"]
        let forkRequest: [String: Any] = [
            "id": 2,
            "method": "thread/fork",
            "params": [
                "threadId": sourceThreadID,
                "path": rollout.path,
                "cwd": cwd.path,
                "deferGoalContinuation": true,
            ],
        ]
        let input = try [initialize, initialized, forkRequest]
            .map { try JSONSerialization.data(withJSONObject: $0) + Data([0x0a]) }
            .reduce(into: Data()) { $0.append($1) }
        let codexHome = URL.expandedFileURL(
            path: targetDevice.codexHome,
            relativeTo: baseURL
        ).standardizedFileURL
        guard fileManager.fileExists(atPath: codexHome.path) else {
            throw ProjectHandoffError.threadForkFailed("target Codex home is missing: \(codexHome.path)")
        }
        var arguments = ["CODEX_HOME=\(codexHome.path)"]
        arguments.append(targetDevice.codexExecutable ?? "codex")
        arguments += ["app-server", "--stdio"]
        let result = try runAppServer(arguments: arguments, input: input, temporaryDirectory: temporary)
        guard result.exitCode == 0 else {
            let stderr = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ProjectHandoffError.threadForkFailed(
                "Codex app-server exited with \(result.exitCode)\(stderr.isEmpty ? "" : ": \(stderr)")"
            )
        }
        let response = try forkResponse(from: result.stdout)
        let destinationID = try string(response, at: ["result", "thread", "id"])
        let forkedFromID = try string(response, at: ["result", "thread", "forkedFromId"])
        var persisted = true
        if verifyPersistedSession {
            let sessions = try SessionScanner().scan(codexHome: codexHome, device: targetDevice.name)
            persisted = sessions.contains { $0.id == destinationID }
            guard persisted else {
                throw ProjectHandoffError.threadForkFailed(
                    "Codex returned fork \(destinationID), but it was not found under \(codexHome.path)"
                )
            }
        }
        return try validate(
            CodexThreadForkResult(
                sourceThreadID: sourceThreadID,
                destinationThreadID: destinationID,
                forkedFromThreadID: forkedFromID,
                workingDirectory: cwd.path,
                persisted: persisted
            ),
            sourceThreadID: sourceThreadID,
            cwd: cwd.path
        )
    }

    private func runAppServer(
        arguments: [String],
        input: Data,
        temporaryDirectory: URL
    ) throws -> ProcessResult {
        let stdoutURL = temporaryDirectory.appendingPathComponent("app-server.stdout")
        let stderrURL = temporaryDirectory.appendingPathComponent("app-server.stderr")
        fileManager.createFile(atPath: stdoutURL.path, contents: nil)
        fileManager.createFile(atPath: stderrURL.path, contents: nil)
        let stdout = try FileHandle(forWritingTo: stdoutURL)
        let stderr = try FileHandle(forWritingTo: stderrURL)
        let stdin = Pipe()
        defer {
            try? stdout.close()
            try? stderr.close()
            try? stdin.fileHandleForWriting.close()
            try? stdin.fileHandleForReading.close()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        try stdin.fileHandleForWriting.write(contentsOf: input)

        let deadline = Date().addingTimeInterval(30)
        var output = Data()
        var receivedForkResponse = false
        while Date() < deadline {
            try stdout.synchronize()
            output = (try? Data(contentsOf: stdoutURL)) ?? Data()
            receivedForkResponse = hasResponse(id: 2, output: output)
            if receivedForkResponse || !process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.025)
        }
        try? stdin.fileHandleForWriting.close()
        if process.isRunning {
            if receivedForkResponse {
                process.waitUntilExit()
            } else {
                process.terminate()
                process.waitUntilExit()
            }
        }
        try stdout.synchronize()
        try stderr.synchronize()
        output = try Data(contentsOf: stdoutURL)
        let errorOutput = try Data(contentsOf: stderrURL)
        guard receivedForkResponse else {
            let detail = String(data: output + errorOutput, encoding: .utf8) ?? "<non-UTF-8 output>"
            throw ProjectHandoffError.threadForkFailed(
                "Codex app-server returned no thread/fork response within 30 seconds: \(detail)"
            )
        }
        return ProcessResult(stdout: output, stderr: errorOutput, exitCode: process.terminationStatus)
    }

    private func hasResponse(id: Int, output: Data) -> Bool {
        output.split(separator: 0x0a).contains { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
            else { return false }
            return (object["id"] as? NSNumber)?.intValue == id
        }
    }

    private func forkResponse(from output: Data) throws -> [String: Any] {
        for line in output.split(separator: 0x0a) {
            guard
                let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                (object["id"] as? NSNumber)?.intValue == 2
            else { continue }
            if let error = object["error"] {
                throw ProjectHandoffError.threadForkFailed("app-server rejected thread/fork: \(error)")
            }
            return object
        }
        let text = String(data: output, encoding: .utf8) ?? "<non-UTF-8 output>"
        throw ProjectHandoffError.threadForkFailed("app-server returned no thread/fork response: \(text)")
    }

    private func string(_ object: [String: Any], at path: [String]) throws -> String {
        var current: Any = object
        for component in path {
            guard let dictionary = current as? [String: Any], let next = dictionary[component] else {
                throw ProjectHandoffError.threadForkFailed("app-server response is missing \(path.joined(separator: "."))")
            }
            current = next
        }
        guard let value = current as? String, !value.isEmpty else {
            throw ProjectHandoffError.threadForkFailed("app-server response has invalid \(path.joined(separator: "."))")
        }
        return value
    }

    private func validate(
        _ result: CodexThreadForkResult,
        sourceThreadID: String,
        cwd: String
    ) throws -> CodexThreadForkResult {
        guard result.sourceThreadID == sourceThreadID,
              result.forkedFromThreadID == sourceThreadID,
              !result.destinationThreadID.isEmpty,
              result.destinationThreadID != sourceThreadID,
              result.workingDirectory == cwd else {
            throw ProjectHandoffError.threadForkFailed("fork result does not match the requested source thread or working directory")
        }
        return result
    }
}
