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

public struct ThreadIndexRefreshIssue: Codable, Equatable, Sendable {
    public var device: String
    public var message: String
    public var preservedThreads: Int

    public init(device: String, message: String, preservedThreads: Int) {
        self.device = device
        self.message = message
        self.preservedThreads = preservedThreads
    }
}

public struct ThreadIndexRefreshReport: Codable, Equatable, Sendable {
    public var index: ThreadIndex
    public var refreshedDevices: [String]
    public var issues: [ThreadIndexRefreshIssue]

    public init(index: ThreadIndex, refreshedDevices: [String], issues: [ThreadIndexRefreshIssue]) {
        self.index = index
        self.refreshedDevices = refreshedDevices
        self.issues = issues
    }
}

public struct ThreadIndexStore {
    private let scanner: SessionScanner
    private let processRunner: ProcessRunner
    private let sshExecutable: String
    private let stateLock: HubStateLock

    public init(
        scanner: SessionScanner = SessionScanner(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh",
        stateLock: HubStateLock = HubStateLock()
    ) {
        self.scanner = scanner
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
        self.stateLock = stateLock
    }

    public func refresh(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval = 15
    ) throws -> ThreadIndex {
        try refreshReport(configuration: configuration, baseURL: baseURL, timeout: timeout).index
    }

    public func refreshReport(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval = 15
    ) throws -> ThreadIndexRefreshReport {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "index refresh"
        ) {
            try refreshUnlocked(configuration: configuration, baseURL: baseURL, timeout: timeout)
        }
    }

    private func refreshUnlocked(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval
    ) throws -> ThreadIndexRefreshReport {
        let previous = try? load(configuration: configuration, baseURL: baseURL)
        var threads: [ThreadRecord] = []
        var refreshedDevices: [String] = []
        var issues: [ThreadIndexRefreshIssue] = []
        for device in configuration.devices {
            do {
                switch device.kind {
                case .local:
                    let home = URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL)
                    threads.append(contentsOf: try scanner.scanIncremental(
                        codexHome: home,
                        device: device.name,
                        cacheURL: scanCacheURL(
                            device: device.name,
                            configuration: configuration,
                            baseURL: baseURL
                        )
                    ).records)
                case .ssh:
                    threads.append(contentsOf: try scanRemote(device, timeout: timeout))
                }
                refreshedDevices.append(device.name)
            } catch {
                let preserved = previous?.threads.filter { $0.device == device.name } ?? []
                threads.append(contentsOf: preserved)
                issues.append(ThreadIndexRefreshIssue(
                    device: device.name,
                    message: String(describing: error),
                    preservedThreads: preserved.count
                ))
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
        return ThreadIndexRefreshReport(
            index: index,
            refreshedDevices: refreshedDevices,
            issues: issues
        )
    }

    public func save(_ index: ThreadIndex, configuration: SyncCodexConfiguration, baseURL: URL) throws {
        let url = indexURL(configuration: configuration, baseURL: baseURL)
        try SecureFileSystem.writePrivate(Serialization.encoder().encode(index), to: url)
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

    private func scanRemote(_ device: DeviceConfiguration, timeout: TimeInterval) throws -> [ThreadRecord] {
        guard let host = device.host else {
            throw ConfigurationError.missingSSHHost(device.name)
        }
        let parts = [
            device.executable,
            "scan",
            "--json",
            "--codex-home", device.codexHome,
            "--device", device.name,
            "--cache", remoteCachePath(device.codexHome),
        ]
        let remoteCommand = parts.map(ShellEscaping.quote).joined(separator: " ")
        let result = try processRunner.run(
            executable: sshExecutable,
            arguments: ["-o", "BatchMode=yes", host, remoteCommand],
            timeout: timeout
        )
        guard var records = try? Serialization.decoder().decode([ThreadRecord].self, from: result.stdout) else {
            throw ThreadIndexError.invalidRemoteOutput(device.name)
        }
        for index in records.indices { records[index].device = device.name }
        return records
    }

    private func scanCacheURL(
        device: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        let safeName = device.map { character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character : "_"
        }
        return URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("scan-cache", isDirectory: true)
            .appendingPathComponent("\(String(safeName)).json")
    }

    private func remoteCachePath(_ codexHome: String) -> String {
        let base = codexHome.hasSuffix("/") ? String(codexHome.dropLast()) : codexHome
        return "\(base)/.sync-codex/scan-cache.json"
    }
}
