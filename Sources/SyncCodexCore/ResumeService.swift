import Foundation

public struct ResumePlan: Equatable, Sendable {
    public var thread: ThreadRecord
    public var device: DeviceConfiguration
    public var executable: String
    public var arguments: [String]
    public var currentDirectory: URL?
    public var displayCommand: String

    public init(
        thread: ThreadRecord,
        device: DeviceConfiguration,
        executable: String,
        arguments: [String],
        currentDirectory: URL?,
        displayCommand: String
    ) {
        self.thread = thread
        self.device = device
        self.executable = executable
        self.arguments = arguments
        self.currentDirectory = currentDirectory
        self.displayCommand = displayCommand
    }
}

public enum ResumeError: Error, CustomStringConvertible {
    case threadNotFound(String)
    case duplicateThread(String)
    case deviceNotFound(String)
    case workingDirectoryMissing(String)
    case notReady(issues: [String], alternative: ResumeOwningHostAlternative)
    case exited(Int32)

    public var description: String {
        switch self {
        case .threadNotFound(let id):
            return "thread not found in index: \(id)"
        case .duplicateThread(let id):
            return "thread ID \(id) exists on multiple devices; refresh or repair the index"
        case .deviceNotFound(let device):
            return "thread belongs to device '\(device)', which is missing from configuration"
        case .workingDirectoryMissing(let path):
            return "thread working directory does not exist on its owning Mac: \(path); "
                + "if the project moved, run 'sync-codex projects relocate --from OLD_PATH --to NEW_PATH'"
        case .notReady(let issues, let alternative):
            return "thread is not ready to resume:\n- \(issues.joined(separator: "\n- "))\n"
                + "Owning host alternative: \(alternative.device) via '\(alternative.command)'"
        case .exited(let status):
            return "Codex resume exited with status \(status)"
        }
    }
}

public struct ResumeService {
    private let processRunner: ProcessRunner

    public init(processRunner: ProcessRunner = ProcessRunner()) {
        self.processRunner = processRunner
    }

    public func plan(
        threadID: String,
        prompt: String?,
        index: ThreadIndex,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        projectPathMappings: [ProjectPathMapping] = [],
        validateLocalPath: Bool = true
    ) throws -> ResumePlan {
        let matches = index.threads.filter { $0.id == threadID }
        guard let thread = matches.first else { throw ResumeError.threadNotFound(threadID) }
        guard matches.count == 1 else { throw ResumeError.duplicateThread(threadID) }
        guard let device = configuration.devices.first(where: { $0.name == thread.device }) else {
            throw ResumeError.deviceNotFound(thread.device)
        }
        let codex = device.codexExecutable ?? "codex"
        let resumeArguments = ["resume", thread.id] + [prompt].compactMap { $0 }

        switch device.kind {
        case .local:
            let resolvedPath = try ProjectPathMappingStore.resolve(
                path: thread.cwd,
                device: device.name,
                mappings: projectPathMappings
            )
            let cwd = URL(fileURLWithPath: resolvedPath)
            if validateLocalPath {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                    throw ResumeError.workingDirectoryMissing(cwd.path)
                }
            }
            let launch = executableAndArguments(command: codex, arguments: resumeArguments)
            let display = "cd \(ShellEscaping.quote(cwd.path)) && "
                + ([codex] + resumeArguments).map(ShellEscaping.quote).joined(separator: " ")
            return ResumePlan(
                thread: thread,
                device: device,
                executable: launch.executable,
                arguments: launch.arguments,
                currentDirectory: cwd,
                displayCommand: display
            )
        case .ssh:
            guard let host = device.host else {
                throw ConfigurationError.missingSSHHost(device.name)
            }
            let resolvedPath = try ProjectPathMappingStore.resolve(
                path: thread.cwd,
                device: device.name,
                mappings: projectPathMappings
            )
            let remoteCommand = "cd \(ShellEscaping.quote(resolvedPath)) && "
                + ([codex] + resumeArguments).map(ShellEscaping.quote).joined(separator: " ")
            return ResumePlan(
                thread: thread,
                device: device,
                executable: "/usr/bin/ssh",
                arguments: ["-t", "-o", "BatchMode=yes", host, remoteCommand],
                currentDirectory: nil,
                displayCommand: (["ssh", "-t", host, remoteCommand])
                    .map(ShellEscaping.quote)
                    .joined(separator: " ")
            )
        }
    }

    public func execute(_ plan: ResumePlan) throws {
        let status = try processRunner.runInteractive(
            executable: plan.executable,
            arguments: plan.arguments,
            currentDirectory: plan.currentDirectory
        )
        guard status == 0 else { throw ResumeError.exited(status) }
    }

    private func executableAndArguments(
        command: String,
        arguments: [String]
    ) -> (executable: String, arguments: [String]) {
        if command.contains("/") {
            return (command, arguments)
        }
        return ("/usr/bin/env", [command] + arguments)
    }
}
