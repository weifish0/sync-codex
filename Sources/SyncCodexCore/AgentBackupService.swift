import CryptoKit
import Foundation

public struct AgentBackup: Codable, Equatable, Sendable, Identifiable {
    public var device: String
    public var name: String
    public var path: String
    public var size: Int
    public var modifiedAt: Date
    public var sha256: String

    public init(device: String, name: String, path: String, size: Int, modifiedAt: Date, sha256: String) {
        self.device = device
        self.name = name
        self.path = path
        self.size = size
        self.modifiedAt = modifiedAt
        self.sha256 = sha256
    }

    public var id: String { "\(device)\u{0}\(name)" }
}

public struct AgentBackupRestorePlan: Codable, Equatable, Sendable {
    public var device: String
    public var backup: AgentBackup
    public var destinationPath: String
    public var currentSHA256: String?
    public var currentExists: Bool
    public var requiresConfirmation: Bool

    public init(
        device: String,
        backup: AgentBackup,
        destinationPath: String,
        currentSHA256: String?,
        currentExists: Bool,
        requiresConfirmation: Bool = true
    ) {
        self.device = device
        self.backup = backup
        self.destinationPath = destinationPath
        self.currentSHA256 = currentSHA256
        self.currentExists = currentExists
        self.requiresConfirmation = requiresConfirmation
    }
}

public struct AgentBackupPrunePlan: Codable, Equatable, Sendable {
    public var device: String
    public var keep: Int
    public var retained: [AgentBackup]
    public var deletions: [AgentBackup]
    public var requiresConfirmation: Bool

    public init(
        device: String,
        keep: Int,
        retained: [AgentBackup],
        deletions: [AgentBackup],
        requiresConfirmation: Bool = true
    ) {
        self.device = device
        self.keep = keep
        self.retained = retained
        self.deletions = deletions
        self.requiresConfirmation = requiresConfirmation
    }
}

public struct AgentBackupRestoreResult: Codable, Equatable, Sendable {
    public var restored: AgentBackup
    public var write: AgentWriteResult
}

public struct AgentBackupPruneResult: Codable, Equatable, Sendable {
    public var device: String
    public var deletedNames: [String]
}

public enum AgentBackupError: Error, CustomStringConvertible {
    case invalidName(String)
    case notFound(String)
    case confirmationRequired
    case stalePlan
    case invalidKeep(Int)
    case invalidRemoteOutput(String)

    public var description: String {
        switch self {
        case .invalidName(let name):
            return "invalid AGENTS backup name: \(name)"
        case .notFound(let name):
            return "AGENTS backup not found: \(name)"
        case .confirmationRequired:
            return "backup restore/prune changes files; pass --apply --confirm after reviewing the plan"
        case .stalePlan:
            return "AGENTS backup state changed after planning; generate a new plan"
        case .invalidKeep(let count):
            return "backup keep count must be zero or greater: \(count)"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid backup data"
        }
    }
}

public struct AgentBackupStore {
    private let fileManager: FileManager
    private let agentStore: AgentFileStore

    public init(fileManager: FileManager = .default, agentStore: AgentFileStore = AgentFileStore()) {
        self.fileManager = fileManager
        self.agentStore = agentStore
    }

    public func list(codexHome: URL, device: String) throws -> [AgentBackup] {
        let directory = backupDirectory(codexHome)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "md" && $0.lastPathComponent.hasPrefix("AGENTS-") }
            .compactMap { url -> AgentBackup? in
                let values = try url.resourceValues(forKeys: [
                    .fileSizeKey, .contentModificationDateKey, .isRegularFileKey,
                ])
                guard values.isRegularFile == true else { return nil }
                let data = try Data(contentsOf: url)
                return AgentBackup(
                    device: device,
                    name: url.lastPathComponent,
                    path: url.path,
                    size: values.fileSize ?? data.count,
                    modifiedAt: values.contentModificationDate ?? .distantPast,
                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                )
            }.sorted {
                if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
                return $0.name > $1.name
            }
    }

    public func restorePlan(
        backupName: String,
        codexHome: URL,
        device: String
    ) throws -> AgentBackupRestorePlan {
        try validate(name: backupName)
        guard let backup = try list(codexHome: codexHome, device: device)
            .first(where: { $0.name == backupName }) else {
            throw AgentBackupError.notFound(backupName)
        }
        let current = try agentStore.read(codexHome: codexHome)
        return AgentBackupRestorePlan(
            device: device,
            backup: backup,
            destinationPath: current.path,
            currentSHA256: current.exists ? current.hash : nil,
            currentExists: current.exists
        )
    }

    public func restore(
        _ plan: AgentBackupRestorePlan,
        codexHome: URL,
        confirmed: Bool
    ) throws -> AgentBackupRestoreResult {
        guard confirmed else { throw AgentBackupError.confirmationRequired }
        let currentPlan = try restorePlan(
            backupName: plan.backup.name,
            codexHome: codexHome,
            device: plan.device
        )
        guard currentPlan == plan else { throw AgentBackupError.stalePlan }
        let data = try Data(contentsOf: URL(fileURLWithPath: plan.backup.path))
        guard let content = String(data: data, encoding: .utf8) else {
            throw AgentFileError.invalidUTF8(plan.backup.path)
        }
        let write = try agentStore.write(content, codexHome: codexHome)
        return AgentBackupRestoreResult(restored: plan.backup, write: write)
    }

    public func prunePlan(keep: Int, codexHome: URL, device: String) throws -> AgentBackupPrunePlan {
        guard keep >= 0 else { throw AgentBackupError.invalidKeep(keep) }
        let backups = try list(codexHome: codexHome, device: device)
        return AgentBackupPrunePlan(
            device: device,
            keep: keep,
            retained: Array(backups.prefix(keep)),
            deletions: Array(backups.dropFirst(keep))
        )
    }

    public func prune(
        _ plan: AgentBackupPrunePlan,
        codexHome: URL,
        confirmed: Bool
    ) throws -> AgentBackupPruneResult {
        guard confirmed else { throw AgentBackupError.confirmationRequired }
        let current = try prunePlan(keep: plan.keep, codexHome: codexHome, device: plan.device)
        guard current == plan else { throw AgentBackupError.stalePlan }
        for backup in plan.deletions {
            try fileManager.removeItem(at: URL(fileURLWithPath: backup.path))
        }
        return AgentBackupPruneResult(
            device: plan.device,
            deletedNames: plan.deletions.map(\.name)
        )
    }

    private func validate(name: String) throws {
        guard !name.isEmpty,
              name == URL(fileURLWithPath: name).lastPathComponent,
              name.hasPrefix("AGENTS-"),
              name.hasSuffix(".md") else {
            throw AgentBackupError.invalidName(name)
        }
    }

    private func backupDirectory(_ codexHome: URL) -> URL {
        codexHome.appendingPathComponent(".sync-codex-backups", isDirectory: true)
    }
}

public struct AgentBackupService {
    private let store: AgentBackupStore
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        store: AgentBackupStore = AgentBackupStore(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.store = store
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func list(device: DeviceConfiguration, baseURL: URL) throws -> [AgentBackup] {
        try invoke(
            device: device,
            baseURL: baseURL,
            local: { home in try store.list(codexHome: home, device: device.name) },
            remoteArguments: ["list"]
        )
    }

    public func restorePlan(
        backupName: String,
        device: DeviceConfiguration,
        baseURL: URL
    ) throws -> AgentBackupRestorePlan {
        try invoke(
            device: device,
            baseURL: baseURL,
            local: { home in try store.restorePlan(backupName: backupName, codexHome: home, device: device.name) },
            remoteArguments: ["restore-plan", "--backup", backupName]
        )
    }

    public func restore(
        _ plan: AgentBackupRestorePlan,
        device: DeviceConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> AgentBackupRestoreResult {
        guard confirmed else { throw AgentBackupError.confirmationRequired }
        return try invoke(
            device: device,
            baseURL: baseURL,
            local: { home in try store.restore(plan, codexHome: home, confirmed: true) },
            remoteArguments: [
                "restore", "--backup", plan.backup.name,
                "--plan", jsonArgument(plan), "--confirm",
            ]
        )
    }

    public func prunePlan(keep: Int, device: DeviceConfiguration, baseURL: URL) throws -> AgentBackupPrunePlan {
        try invoke(
            device: device,
            baseURL: baseURL,
            local: { home in try store.prunePlan(keep: keep, codexHome: home, device: device.name) },
            remoteArguments: ["prune-plan", "--keep", String(keep)]
        )
    }

    public func prune(
        _ plan: AgentBackupPrunePlan,
        device: DeviceConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> AgentBackupPruneResult {
        guard confirmed else { throw AgentBackupError.confirmationRequired }
        return try invoke(
            device: device,
            baseURL: baseURL,
            local: { home in try store.prune(plan, codexHome: home, confirmed: true) },
            remoteArguments: [
                "prune", "--keep", String(plan.keep),
                "--plan", jsonArgument(plan), "--confirm",
            ]
        )
    }

    private func invoke<T: Codable>(
        device: DeviceConfiguration,
        baseURL: URL,
        local: (URL) throws -> T,
        remoteArguments: [String]
    ) throws -> T {
        switch device.kind {
        case .local:
            return try local(URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL))
        case .ssh:
            guard let host = device.host else { throw ConfigurationError.missingSSHHost(device.name) }
            let parts = [
                device.executable, "agents", "backup-file",
            ] + remoteArguments + [
                "--device", device.name,
                "--codex-home", device.codexHome,
                "--json",
            ]
            let command = parts.map(ShellEscaping.quote).joined(separator: " ")
            let output = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command]
            ).stdout
            guard let value = try? Serialization.decoder().decode(T.self, from: output) else {
                throw AgentBackupError.invalidRemoteOutput(device.name)
            }
            return value
        }
    }

    private func jsonArgument<T: Encodable>(_ value: T) -> String {
        let data = try! Serialization.encoder(pretty: false).encode(value)
        return data.base64EncodedString()
    }
}
