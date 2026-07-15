import Foundation

public enum ConfigurationError: Error, CustomStringConvertible {
    case alreadyExists(String)
    case unsupportedSchema(Int)
    case missingSSHHost(String)
    case noDevices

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
        }
    }
}

public struct ConfigurationStore {
    public static let defaultPath = ".sync-codex/config.json"

    public init() {}

    public func createDefault(at url: URL, force: Bool = false) throws -> SyncCodexConfiguration {
        if FileManager.default.fileExists(atPath: url.path), !force {
            throw ConfigurationError.alreadyExists(url.path)
        }

        let hostName = Host.current().localizedName?
            .lowercased()
            .replacingOccurrences(of: " ", with: "-") ?? "local-mac"
        let configuration = SyncCodexConfiguration(
            devices: [DeviceConfiguration(name: hostName, kind: .local)]
        )
        try write(configuration, to: url)
        return configuration
    }

    public func load(from url: URL) throws -> SyncCodexConfiguration {
        let configuration = try Serialization.decoder().decode(
            SyncCodexConfiguration.self,
            from: Data(contentsOf: url)
        )
        guard configuration.schemaVersion == 1 else {
            throw ConfigurationError.unsupportedSchema(configuration.schemaVersion)
        }
        guard !configuration.devices.isEmpty else {
            throw ConfigurationError.noDevices
        }
        for device in configuration.devices where device.kind == .ssh && device.host?.isEmpty != false {
            throw ConfigurationError.missingSSHHost(device.name)
        }
        return configuration
    }

    public func write(_ configuration: SyncCodexConfiguration, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try Serialization.encoder().encode(configuration)
        try data.write(to: url, options: .atomic)
    }
}

