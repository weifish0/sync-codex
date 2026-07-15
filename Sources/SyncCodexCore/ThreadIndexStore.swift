import Foundation

public enum ThreadIndexError: Error, CustomStringConvertible {
    case missingIndex(String)
    case invalidRemoteOutput(String)

    public var description: String {
        switch self {
        case .missingIndex(let path):
            return "thread index is missing at \(path); run 'sync-codex index refresh' first"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid scan output"
        }
    }
}

public struct ThreadIndexStore {
    private let scanner: SessionScanner
    private let processRunner: ProcessRunner

    public init(scanner: SessionScanner = SessionScanner(), processRunner: ProcessRunner = ProcessRunner()) {
        self.scanner = scanner
        self.processRunner = processRunner
    }

    public func refresh(configuration: SyncCodexConfiguration, baseURL: URL) throws -> ThreadIndex {
        var threads: [ThreadRecord] = []
        for device in configuration.devices {
            switch device.kind {
            case .local:
                let home = URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL)
                threads.append(contentsOf: try scanner.scan(codexHome: home, device: device.name))
            case .ssh:
                threads.append(contentsOf: try scanRemote(device))
            }
        }

        let index = ThreadIndex(
            threads: threads.sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                if lhs.device != rhs.device { return lhs.device < rhs.device }
                return lhs.id < rhs.id
            }
        )
        try save(index, configuration: configuration, baseURL: baseURL)
        return index
    }

    public func save(_ index: ThreadIndex, configuration: SyncCodexConfiguration, baseURL: URL) throws {
        let url = indexURL(configuration: configuration, baseURL: baseURL)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Serialization.encoder().encode(index).write(to: url, options: .atomic)
    }

    public func load(configuration: SyncCodexConfiguration, baseURL: URL) throws -> ThreadIndex {
        let url = indexURL(configuration: configuration, baseURL: baseURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ThreadIndexError.missingIndex(url.path)
        }
        return try Serialization.decoder().decode(ThreadIndex.self, from: Data(contentsOf: url))
    }

    public func indexURL(configuration: SyncCodexConfiguration, baseURL: URL) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("index.json")
    }

    private func scanRemote(_ device: DeviceConfiguration) throws -> [ThreadRecord] {
        guard let host = device.host else {
            throw ConfigurationError.missingSSHHost(device.name)
        }
        let parts = [
            device.executable,
            "scan",
            "--json",
            "--codex-home", device.codexHome,
            "--device", device.name,
        ]
        let remoteCommand = parts.map(ShellEscaping.quote).joined(separator: " ")
        let result = try processRunner.run(
            executable: "/usr/bin/ssh",
            arguments: ["-o", "BatchMode=yes", host, remoteCommand]
        )
        guard let records = try? Serialization.decoder().decode([ThreadRecord].self, from: result.stdout) else {
            throw ThreadIndexError.invalidRemoteOutput(device.name)
        }
        return records
    }
}

