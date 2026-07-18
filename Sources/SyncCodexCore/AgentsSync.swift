import CryptoKit
import Foundation

public struct AgentFileSnapshot: Codable, Equatable, Sendable {
    public var exists: Bool
    public var content: String
    public var hash: String
    public var path: String

    public init(exists: Bool, content: String, path: String) {
        self.exists = exists
        self.content = content
        self.hash = ContentHash.sha256(content)
        self.path = path
    }
}

public struct AgentWriteResult: Codable, Equatable, Sendable {
    public var path: String
    public var backupPath: String?

    public init(path: String, backupPath: String?) {
        self.path = path
        self.backupPath = backupPath
    }
}

public enum ContentHash {
    public static func sha256(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

public enum AgentFileError: Error, CustomStringConvertible {
    case invalidUTF8(String)
    case missingSource(String)
    case unknownDevice(String)
    case invalidRemoteOutput(String)
    case initialConflict(String, String)
    case targetModified(String)
    case mergeConflict(String)
    case mergeFailed(String)

    public var description: String {
        switch self {
        case .invalidUTF8(let path):
            return "AGENTS.md is not valid UTF-8: \(path)"
        case .missingSource(let device):
            return "source device '\(device)' has no AGENTS.md"
        case .unknownDevice(let device):
            return "unknown device: \(device)"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid AGENTS.md data"
        case .initialConflict(let source, let target):
            return "\(source) and \(target) have different AGENTS.md files with no common base; review 'agents diff' and rerun with --force to choose the source"
        case .targetModified(let target):
            return "\(target) changed while the selected source stayed at the common base; reverse --from/--to or use --force"
        case .mergeConflict(let path):
            return "both AGENTS.md files changed with overlapping edits; conflict preview saved to \(path)"
        case .mergeFailed(let message):
            return "three-way merge failed: \(message)"
        }
    }
}

public struct AgentFileStore {
    public init() {}

    public func read(codexHome: URL) throws -> AgentFileSnapshot {
        let url = codexHome.appendingPathComponent("AGENTS.md")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentFileSnapshot(exists: false, content: "", path: url.path)
        }
        let data = try Data(contentsOf: url)
        guard let content = String(data: data, encoding: .utf8) else {
            throw AgentFileError.invalidUTF8(url.path)
        }
        return AgentFileSnapshot(exists: true, content: content, path: url.path)
    }

    public func write(_ content: String, codexHome: URL) throws -> AgentWriteResult {
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        let destination = codexHome.appendingPathComponent("AGENTS.md")
        var backupPath: String?

        if FileManager.default.fileExists(atPath: destination.path) {
            let backupDirectory = codexHome.appendingPathComponent(
                ".sync-codex-backups",
                isDirectory: true
            )
            try SecureFileSystem.createPrivateDirectory(at: backupDirectory)
            let timestamp = Self.backupTimestamp()
            let suffix = String(UUID().uuidString.prefix(8)).lowercased()
            let backup = backupDirectory.appendingPathComponent("AGENTS-\(timestamp)-\(suffix).md")
            try FileManager.default.copyItem(at: destination, to: backup)
            try SecureFileSystem.protectFile(at: backup)
            backupPath = backup.path
        }

        try Data(content.utf8).write(to: destination, options: .atomic)
        try SecureFileSystem.protectFile(at: destination)
        return AgentWriteResult(path: destination.path, backupPath: backupPath)
    }

    private static func backupTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }
}

public struct AgentSyncOutcome: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case alreadySynchronized
        case copied
        case merged
        case forced
    }

    public var kind: Kind
    public var hash: String
    public var backups: [String]

    public init(kind: Kind, hash: String, backups: [String] = []) {
        self.kind = kind
        self.hash = hash
        self.backups = backups
    }
}

public struct AgentSyncService {
    private let processRunner: ProcessRunner
    private let localStore: AgentFileStore
    private let sshExecutable: String
    private let stateLock: HubStateLock

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        localStore: AgentFileStore = AgentFileStore(),
        sshExecutable: String = "/usr/bin/ssh",
        stateLock: HubStateLock = HubStateLock()
    ) {
        self.processRunner = processRunner
        self.localStore = localStore
        self.sshExecutable = sshExecutable
        self.stateLock = stateLock
    }

    public func snapshots(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> [(DeviceConfiguration, AgentFileSnapshot)] {
        try configuration.devices.map { device in
            (device, try read(device: device, baseURL: baseURL))
        }
    }

    public func diff(
        from sourceName: String,
        to targetName: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> String {
        let source = try device(named: sourceName, configuration: configuration)
        let target = try device(named: targetName, configuration: configuration)
        let sourceSnapshot = try read(device: source, baseURL: baseURL)
        let targetSnapshot = try read(device: target, baseURL: baseURL)
        return try unifiedDiff(
            sourceSnapshot.content,
            targetSnapshot.content,
            sourceLabel: source.name,
            targetLabel: target.name
        )
    }

    public func sync(
        from sourceName: String,
        to targetName: String,
        force: Bool,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentSyncOutcome {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "AGENTS sync"
        ) {
            try syncUnlocked(
                from: sourceName,
                to: targetName,
                force: force,
                configuration: configuration,
                baseURL: baseURL
            )
        }
    }

    private func syncUnlocked(
        from sourceName: String,
        to targetName: String,
        force: Bool,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentSyncOutcome {
        let source = try device(named: sourceName, configuration: configuration)
        let target = try device(named: targetName, configuration: configuration)
        let sourceSnapshot = try read(device: source, baseURL: baseURL)
        let targetSnapshot = try read(device: target, baseURL: baseURL)
        guard sourceSnapshot.exists else {
            throw AgentFileError.missingSource(source.name)
        }

        let pair = pairStateURLs(
            source: source.name,
            target: target.name,
            configuration: configuration,
            baseURL: baseURL
        )

        if sourceSnapshot.hash == targetSnapshot.hash {
            try saveBase(sourceSnapshot.content, urls: pair)
            return AgentSyncOutcome(kind: .alreadySynchronized, hash: sourceSnapshot.hash)
        }

        guard FileManager.default.fileExists(atPath: pair.base.path) else {
            guard force || !targetSnapshot.exists else {
                throw AgentFileError.initialConflict(source.name, target.name)
            }
            let result = try write(sourceSnapshot.content, device: target, baseURL: baseURL)
            try saveBase(sourceSnapshot.content, urls: pair)
            return AgentSyncOutcome(
                kind: force ? .forced : .copied,
                hash: sourceSnapshot.hash,
                backups: [result.backupPath].compactMap { $0 }
            )
        }

        let baseContent = try String(contentsOf: pair.base, encoding: .utf8)
        let baseHash = ContentHash.sha256(baseContent)

        if force {
            let result = try write(sourceSnapshot.content, device: target, baseURL: baseURL)
            try saveBase(sourceSnapshot.content, urls: pair)
            return AgentSyncOutcome(
                kind: .forced,
                hash: sourceSnapshot.hash,
                backups: [result.backupPath].compactMap { $0 }
            )
        }

        if targetSnapshot.hash == baseHash {
            let result = try write(sourceSnapshot.content, device: target, baseURL: baseURL)
            try saveBase(sourceSnapshot.content, urls: pair)
            return AgentSyncOutcome(
                kind: .copied,
                hash: sourceSnapshot.hash,
                backups: [result.backupPath].compactMap { $0 }
            )
        }

        if sourceSnapshot.hash == baseHash {
            throw AgentFileError.targetModified(target.name)
        }

        let merge = try threeWayMerge(
            source: sourceSnapshot.content,
            base: baseContent,
            target: targetSnapshot.content
        )
        guard merge.clean else {
            try SecureFileSystem.writePrivate(Data(merge.content.utf8), to: pair.conflict)
            throw AgentFileError.mergeConflict(pair.conflict.path)
        }

        let sourceResult = try write(merge.content, device: source, baseURL: baseURL)
        let targetResult = try write(merge.content, device: target, baseURL: baseURL)
        try saveBase(merge.content, urls: pair)
        return AgentSyncOutcome(
            kind: .merged,
            hash: ContentHash.sha256(merge.content),
            backups: [sourceResult.backupPath, targetResult.backupPath].compactMap { $0 }
        )
    }

    public func read(device: DeviceConfiguration, baseURL: URL) throws -> AgentFileSnapshot {
        switch device.kind {
        case .local:
            return try localStore.read(
                codexHome: URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL)
            )
        case .ssh:
            guard let host = device.host else {
                throw ConfigurationError.missingSSHHost(device.name)
            }
            let command = remoteCommand([
                device.executable,
                "agents", "file", "read",
                "--codex-home", device.codexHome,
                "--json",
            ])
            let result = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command]
            )
            guard let snapshot = try? Serialization.decoder().decode(
                AgentFileSnapshot.self,
                from: result.stdout
            ) else {
                throw AgentFileError.invalidRemoteOutput(device.name)
            }
            return snapshot
        }
    }

    public func write(
        _ content: String,
        device: DeviceConfiguration,
        baseURL: URL
    ) throws -> AgentWriteResult {
        switch device.kind {
        case .local:
            return try localStore.write(
                content,
                codexHome: URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL)
            )
        case .ssh:
            guard let host = device.host else {
                throw ConfigurationError.missingSSHHost(device.name)
            }
            let command = remoteCommand([
                device.executable,
                "agents", "file", "write",
                "--codex-home", device.codexHome,
                "--stdin", "--json",
            ])
            let result = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command],
                input: Data(content.utf8)
            )
            guard let writeResult = try? Serialization.decoder().decode(
                AgentWriteResult.self,
                from: result.stdout
            ) else {
                throw AgentFileError.invalidRemoteOutput(device.name)
            }
            return writeResult
        }
    }

    private func device(
        named name: String,
        configuration: SyncCodexConfiguration
    ) throws -> DeviceConfiguration {
        guard let device = configuration.devices.first(where: { $0.name == name }) else {
            throw AgentFileError.unknownDevice(name)
        }
        return device
    }

    private func pairStateURLs(
        source: String,
        target: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> (base: URL, conflict: URL) {
        let key = [source, target].sorted().joined(separator: "\u{0}")
        let identifier = String(ContentHash.sha256(key).prefix(16))
        let directory = URL.expandedFileURL(
            path: configuration.stateDirectory,
            relativeTo: baseURL
        ).appendingPathComponent("agents", isDirectory: true)
        return (
            directory.appendingPathComponent("\(identifier).base.md"),
            directory.appendingPathComponent("\(identifier).conflict.md")
        )
    }

    private func saveBase(_ content: String, urls: (base: URL, conflict: URL)) throws {
        try SecureFileSystem.writePrivate(Data(content.utf8), to: urls.base)
        try? FileManager.default.removeItem(at: urls.conflict)
    }

    private func threeWayMerge(
        source: String,
        base: String,
        target: String
    ) throws -> (clean: Bool, content: String) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let targetURL = directory.appendingPathComponent("target.md")
        let baseURL = directory.appendingPathComponent("base.md")
        let sourceURL = directory.appendingPathComponent("source.md")
        try Data(target.utf8).write(to: targetURL)
        try Data(base.utf8).write(to: baseURL)
        try Data(source.utf8).write(to: sourceURL)

        let result = try processRunner.run(
            executable: "/usr/bin/git",
            arguments: [
                "merge-file", "-p",
                "-L", "target",
                "-L", "common-base",
                "-L", "source",
                targetURL.path,
                baseURL.path,
                sourceURL.path,
            ],
            check: false
        )
        guard let content = String(data: result.stdout, encoding: .utf8) else {
            throw AgentFileError.mergeFailed("git merge-file returned non-UTF-8 output")
        }
        switch result.exitCode {
        case 0:
            return (true, content)
        case 1:
            return (false, content)
        default:
            let message = String(data: result.stderr, encoding: .utf8) ?? "exit \(result.exitCode)"
            throw AgentFileError.mergeFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func unifiedDiff(
        _ source: String,
        _ target: String,
        sourceLabel: String,
        targetLabel: String
    ) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.md")
        let targetURL = directory.appendingPathComponent("target.md")
        try Data(source.utf8).write(to: sourceURL)
        try Data(target.utf8).write(to: targetURL)
        let result = try processRunner.run(
            executable: "/usr/bin/diff",
            arguments: [
                "-u",
                "--label", sourceLabel,
                "--label", targetLabel,
                sourceURL.path,
                targetURL.path,
            ],
            check: false
        )
        if result.exitCode > 1 {
            throw ProcessRunnerError.commandFailed(
                "/usr/bin/diff",
                result.exitCode,
                String(data: result.stderr, encoding: .utf8) ?? ""
            )
        }
        return String(data: result.stdout, encoding: .utf8) ?? ""
    }

    private func remoteCommand(_ parts: [String]) -> String {
        parts.map(ShellEscaping.quote).joined(separator: " ")
    }
}
