import CryptoKit
import Foundation

public enum ConfigurationError: Error, CustomStringConvertible {
    case alreadyExists(String)
    case unsupportedSchema(Int)
    case missingSSHHost(String)
    case noDevices
    case duplicateDevice(String)

    public var description: String {
        switch self {
        case .alreadyExists(let path):
            return "configuration already exists at \(path); pass --force to replace it"
        case .unsupportedSchema(let version):
            return "unsupported configuration schema version \(version)"
        case .missingSSHHost(let device):
            return "SSH device '\(device)' is missing its host"
        case .noDevices:
            return "configuration contains no devices"
        case .duplicateDevice(let device):
            return "configuration contains duplicate device name '\(device)'"
        }
    }
}

public struct ConfigurationStore {
    public static let defaultPath = ".sync-codex/config.json"
    public static let currentSchemaVersion = 2
    public static let readableSchemaVersions: ClosedRange<Int> = 1...2

    public init() {}

    public func createDefault(at url: URL, force: Bool = false) throws -> SyncCodexConfiguration {
        if FileManager.default.fileExists(atPath: url.path), !force {
            throw ConfigurationError.alreadyExists(url.path)
        }

        let rawHostName = Host.current().localizedName ?? "local-mac"
        let hostName = rawHostName
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let configuration = SyncCodexConfiguration(
            devices: [DeviceConfiguration(name: hostName, kind: .local)]
        )
        try write(configuration, to: url)
        return configuration
    }

    public func load(from url: URL) throws -> SyncCodexConfiguration {
        var configuration = try Serialization.decoder().decode(
            SyncCodexConfiguration.self,
            from: Data(contentsOf: url)
        )
        guard Self.readableSchemaVersions.contains(configuration.schemaVersion) else {
            throw ConfigurationError.unsupportedSchema(configuration.schemaVersion)
        }
        configuration.schemaVersion = Self.currentSchemaVersion
        try validate(configuration)
        return configuration
    }

    public func write(_ configuration: SyncCodexConfiguration, to url: URL) throws {
        guard configuration.schemaVersion == Self.currentSchemaVersion else {
            throw ConfigurationError.unsupportedSchema(configuration.schemaVersion)
        }
        try validate(configuration)
        let data = try Serialization.encoder().encode(configuration)
        try SecureFileSystem.writePrivate(data, to: url)
    }

    private func validate(_ configuration: SyncCodexConfiguration) throws {
        guard !configuration.devices.isEmpty else {
            throw ConfigurationError.noDevices
        }
        var names = Set<String>()
        for device in configuration.devices {
            guard names.insert(device.name).inserted else {
                throw ConfigurationError.duplicateDevice(device.name)
            }
        }
        for device in configuration.devices where device.kind == .ssh && device.host?.isEmpty != false {
            throw ConfigurationError.missingSSHHost(device.name)
        }
    }
}

public struct ConfigurationUpgradePlan: Codable, Equatable, Sendable {
    public var configurationPath: String
    public var fromSchemaVersion: Int
    public var toSchemaVersion: Int
    public var upgradeRequired: Bool
    public var sourceSHA256: String
    public var backupPath: String?
    public var changes: [String]
    public var requiresConfirmation: Bool

    public init(
        configurationPath: String,
        fromSchemaVersion: Int,
        toSchemaVersion: Int,
        upgradeRequired: Bool,
        sourceSHA256: String,
        backupPath: String?,
        changes: [String],
        requiresConfirmation: Bool
    ) {
        self.configurationPath = configurationPath
        self.fromSchemaVersion = fromSchemaVersion
        self.toSchemaVersion = toSchemaVersion
        self.upgradeRequired = upgradeRequired
        self.sourceSHA256 = sourceSHA256
        self.backupPath = backupPath
        self.changes = changes
        self.requiresConfirmation = requiresConfirmation
    }
}

public enum ConfigurationUpgradeError: Error, CustomStringConvertible {
    case confirmationRequired
    case stalePlan
    case backupConflict(String)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "configuration upgrade writes a migrated file; pass --apply --confirm after reviewing the plan"
        case .stalePlan:
            return "configuration changed after the upgrade plan was created; generate a new plan"
        case .backupConflict(let path):
            return "configuration backup already exists with different contents: \(path)"
        }
    }
}

public struct ConfigurationMigrationService {
    private let fileManager: FileManager
    private let store: ConfigurationStore

    public init(
        fileManager: FileManager = .default,
        store: ConfigurationStore = ConfigurationStore()
    ) {
        self.fileManager = fileManager
        self.store = store
    }

    public func plan(configurationURL: URL) throws -> ConfigurationUpgradePlan {
        let url = configurationURL.standardizedFileURL
        let data = try Data(contentsOf: url)
        let version = try schemaVersion(in: data)
        guard ConfigurationStore.readableSchemaVersions.contains(version) else {
            throw ConfigurationError.unsupportedSchema(version)
        }
        _ = try store.load(from: url)
        let digest = sha256(data)
        let required = version < ConfigurationStore.currentSchemaVersion
        let backup = required
            ? url.deletingLastPathComponent()
                .appendingPathComponent("config-backups", isDirectory: true)
                .appendingPathComponent("config-v\(version)-\(digest.prefix(12)).json")
                .path
            : nil
        return ConfigurationUpgradePlan(
            configurationPath: url.path,
            fromSchemaVersion: version,
            toSchemaVersion: ConfigurationStore.currentSchemaVersion,
            upgradeRequired: required,
            sourceSHA256: digest,
            backupPath: backup,
            changes: required
                ? [
                    "set schemaVersion to \(ConfigurationStore.currentSchemaVersion)",
                    "validate unique device names and existing SSH host requirements",
                ]
                : [],
            requiresConfirmation: required
        )
    }

    public func apply(
        _ plan: ConfigurationUpgradePlan,
        configurationURL: URL,
        confirmed: Bool
    ) throws -> SyncCodexConfiguration {
        let url = configurationURL.standardizedFileURL
        guard url.path == plan.configurationPath else { throw ConfigurationUpgradeError.stalePlan }
        let data = try Data(contentsOf: url)
        guard sha256(data) == plan.sourceSHA256,
              try schemaVersion(in: data) == plan.fromSchemaVersion else {
            throw ConfigurationUpgradeError.stalePlan
        }
        guard plan.upgradeRequired else { return try store.load(from: url) }
        guard confirmed else { throw ConfigurationUpgradeError.confirmationRequired }
        guard let backupPath = plan.backupPath else { throw ConfigurationUpgradeError.stalePlan }
        let backup = URL(fileURLWithPath: backupPath)
        if fileManager.fileExists(atPath: backup.path) {
            guard try Data(contentsOf: backup) == data else {
                throw ConfigurationUpgradeError.backupConflict(backup.path)
            }
        } else {
            try SecureFileSystem.writePrivate(data, to: backup)
        }

        var configuration = try Serialization.decoder().decode(SyncCodexConfiguration.self, from: data)
        configuration.schemaVersion = ConfigurationStore.currentSchemaVersion
        try store.write(configuration, to: url)
        return try store.load(from: url)
    }

    private func schemaVersion(in data: Data) throws -> Int {
        struct VersionEnvelope: Decodable { var schemaVersion: Int }
        return try Serialization.decoder().decode(VersionEnvelope.self, from: data).schemaVersion
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
