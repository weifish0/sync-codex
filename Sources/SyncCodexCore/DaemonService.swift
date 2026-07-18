import Darwin
import CryptoKit
import Foundation

public struct DaemonStatus: Codable, Equatable, Sendable {
    public var processID: Int32
    public var version: String
    public var startedAt: Date
    public var lastCycleStartedAt: Date
    public var lastCycleCompletedAt: Date
    public var nextCycleAt: Date?
    public var cycle: Int
    public var indexedThreads: Int
    public var refreshedDevices: [String]
    public var issues: [ThreadIndexRefreshIssue]
    public var lastError: String?

    public init(
        processID: Int32,
        version: String,
        startedAt: Date,
        lastCycleStartedAt: Date,
        lastCycleCompletedAt: Date,
        nextCycleAt: Date?,
        cycle: Int,
        indexedThreads: Int,
        refreshedDevices: [String],
        issues: [ThreadIndexRefreshIssue],
        lastError: String? = nil
    ) {
        self.processID = processID
        self.version = version
        self.startedAt = startedAt
        self.lastCycleStartedAt = lastCycleStartedAt
        self.lastCycleCompletedAt = lastCycleCompletedAt
        self.nextCycleAt = nextCycleAt
        self.cycle = cycle
        self.indexedThreads = indexedThreads
        self.refreshedDevices = refreshedDevices
        self.issues = issues
        self.lastError = lastError
    }
}

public enum DaemonError: Error, CustomStringConvertible {
    case invalidInterval(TimeInterval)
    case statusMissing(String)
    case confirmationRequired
    case stalePlan
    case serviceMissing(String)

    public var description: String {
        switch self {
        case .invalidInterval(let interval):
            return "daemon interval must be greater than zero: \(interval)"
        case .statusMissing(let path):
            return "daemon status is not available at \(path)"
        case .confirmationRequired:
            return "LaunchAgent installation/removal changes user services; pass --apply --confirm after reviewing the plan"
        case .stalePlan:
            return "LaunchAgent state changed after planning; generate a new plan"
        case .serviceMissing(let path):
            return "LaunchAgent is not installed at \(path)"
        }
    }
}

public struct DaemonService {
    private let indexStore: ThreadIndexStore
    private let notificationService: NotificationService
    private let fileManager: FileManager

    public init(
        indexStore: ThreadIndexStore = ThreadIndexStore(),
        notificationService: NotificationService = NotificationService(),
        fileManager: FileManager = .default
    ) {
        self.indexStore = indexStore
        self.notificationService = notificationService
        self.fileManager = fileManager
    }

    public func runOnce(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval,
        interval: TimeInterval? = nil,
        startedAt: Date = Date(),
        cycle: Int = 1
    ) throws -> DaemonStatus {
        if let interval, interval <= 0 { throw DaemonError.invalidInterval(interval) }
        let cycleStarted = Date()
        do {
            let report = try indexStore.refreshReport(
                configuration: configuration,
                baseURL: baseURL,
                timeout: timeout
            )
            let completed = Date()
            let status = DaemonStatus(
                processID: getpid(),
                version: SyncCodexVersion.current,
                startedAt: startedAt,
                lastCycleStartedAt: cycleStarted,
                lastCycleCompletedAt: completed,
                nextCycleAt: interval.map { completed.addingTimeInterval($0) },
                cycle: cycle,
                indexedThreads: report.index.threads.count,
                refreshedDevices: report.refreshedDevices,
                issues: report.issues
            )
            try save(status, configuration: configuration, baseURL: baseURL)
            _ = try? notificationService.emitAutomatic(
                kind: .completed,
                title: "sync-codex index refreshed",
                message: "Indexed \(status.indexedThreads) threads across \(status.refreshedDevices.count) devices.",
                source: "daemon",
                configuration: configuration,
                baseURL: baseURL
            )
            return status
        } catch {
            let completed = Date()
            let status = DaemonStatus(
                processID: getpid(),
                version: SyncCodexVersion.current,
                startedAt: startedAt,
                lastCycleStartedAt: cycleStarted,
                lastCycleCompletedAt: completed,
                nextCycleAt: interval.map { completed.addingTimeInterval($0) },
                cycle: cycle,
                indexedThreads: (try? indexStore.load(configuration: configuration, baseURL: baseURL).threads.count) ?? 0,
                refreshedDevices: [],
                issues: [],
                lastError: String(describing: error)
            )
            try? save(status, configuration: configuration, baseURL: baseURL)
            _ = try? notificationService.emitAutomatic(
                kind: .error,
                title: "sync-codex daemon error",
                message: "A background index refresh failed. Check daemon status for details.",
                source: "daemon",
                configuration: configuration,
                baseURL: baseURL
            )
            throw error
        }
    }

    public func run(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        interval: TimeInterval,
        timeout: TimeInterval
    ) throws -> Never {
        guard interval > 0 else { throw DaemonError.invalidInterval(interval) }
        let startedAt = Date()
        var cycle = 1
        while true {
            do {
                _ = try runOnce(
                    configuration: configuration,
                    baseURL: baseURL,
                    timeout: timeout,
                    interval: interval,
                    startedAt: startedAt,
                    cycle: cycle
                )
            } catch {
                FileHandle.standardError.write(Data("daemon cycle \(cycle) failed: \(error)\n".utf8))
            }
            cycle += 1
            Thread.sleep(forTimeInterval: interval)
        }
    }

    public func loadStatus(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> DaemonStatus {
        let url = statusURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { throw DaemonError.statusMissing(url.path) }
        return try Serialization.decoder().decode(DaemonStatus.self, from: Data(contentsOf: url))
    }

    public func statusURL(configuration: SyncCodexConfiguration, baseURL: URL) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("daemon-status.json")
    }

    private func save(
        _ status: DaemonStatus,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(status),
            to: statusURL(configuration: configuration, baseURL: baseURL)
        )
    }
}

public struct LaunchAgentPlan: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case install
        case noChanges
        case uninstall
    }

    public var action: Action
    public var label: String
    public var plistPath: String
    public var executablePath: String
    public var configurationPath: String
    public var interval: TimeInterval
    public var timeout: TimeInterval
    public var plistContent: String?
    public var existingSHA256: String?
    public var backupPath: String?
    public var requiresConfirmation: Bool

    public init(
        action: Action,
        label: String,
        plistPath: String,
        executablePath: String,
        configurationPath: String,
        interval: TimeInterval,
        timeout: TimeInterval,
        plistContent: String?,
        existingSHA256: String?,
        backupPath: String?,
        requiresConfirmation: Bool
    ) {
        self.action = action
        self.label = label
        self.plistPath = plistPath
        self.executablePath = executablePath
        self.configurationPath = configurationPath
        self.interval = interval
        self.timeout = timeout
        self.plistContent = plistContent
        self.existingSHA256 = existingSHA256
        self.backupPath = backupPath
        self.requiresConfirmation = requiresConfirmation
    }
}

public struct LaunchAgentResult: Codable, Equatable, Sendable {
    public var action: LaunchAgentPlan.Action
    public var plistPath: String
    public var backupPath: String?
    public var loaded: Bool
}

public struct LaunchAgentService {
    public static let label = "com.sync-codex.hub"

    private let fileManager: FileManager
    private let processRunner: ProcessRunner
    private let launchctlExecutable: String
    private let homeDirectory: URL
    private let userID: uid_t

    public init(
        fileManager: FileManager = .default,
        processRunner: ProcessRunner = ProcessRunner(),
        launchctlExecutable: String = "/bin/launchctl",
        homeDirectory: URL? = nil,
        userID: uid_t = getuid()
    ) {
        self.fileManager = fileManager
        self.processRunner = processRunner
        self.launchctlExecutable = launchctlExecutable
        self.homeDirectory = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        self.userID = userID
    }

    public func installPlan(
        executablePath: String,
        configurationPath: String,
        interval: TimeInterval,
        timeout: TimeInterval,
        stateDirectory: String,
        baseURL: URL
    ) throws -> LaunchAgentPlan {
        guard interval > 0 else { throw DaemonError.invalidInterval(interval) }
        let executable = URL(fileURLWithPath: executablePath).standardizedFileURL
        let configuration = URL(fileURLWithPath: configurationPath).standardizedFileURL
        let plist = plistURL()
        let content = plistContent(
            executable: executable.path,
            configuration: configuration.path,
            interval: interval,
            timeout: timeout,
            stateDirectory: URL.expandedFileURL(path: stateDirectory, relativeTo: baseURL)
        )
        let existing = try? Data(contentsOf: plist)
        let expected = Data(content.utf8)
        let noChanges = existing == expected
        let existingHash = existing.map(ContentHash.sha256)
        let backup = existing.map { data in
            URL.expandedFileURL(path: stateDirectory, relativeTo: baseURL)
                .appendingPathComponent("launchd-backups", isDirectory: true)
                .appendingPathComponent("\(Self.label)-\(ContentHash.sha256(data).prefix(12)).plist")
                .path
        }
        return LaunchAgentPlan(
            action: noChanges ? .noChanges : .install,
            label: Self.label,
            plistPath: plist.path,
            executablePath: executable.path,
            configurationPath: configuration.path,
            interval: interval,
            timeout: timeout,
            plistContent: content,
            existingSHA256: existingHash,
            backupPath: backup,
            requiresConfirmation: !noChanges
        )
    }

    public func uninstallPlan(stateDirectory: String, baseURL: URL) throws -> LaunchAgentPlan {
        let plist = plistURL()
        guard let data = try? Data(contentsOf: plist) else { throw DaemonError.serviceMissing(plist.path) }
        return LaunchAgentPlan(
            action: .uninstall,
            label: Self.label,
            plistPath: plist.path,
            executablePath: "",
            configurationPath: "",
            interval: 0,
            timeout: 0,
            plistContent: nil,
            existingSHA256: ContentHash.sha256(data),
            backupPath: URL.expandedFileURL(path: stateDirectory, relativeTo: baseURL)
                .appendingPathComponent("launchd-backups", isDirectory: true)
                .appendingPathComponent("\(Self.label)-uninstalled-\(ContentHash.sha256(data).prefix(12)).plist")
                .path,
            requiresConfirmation: true
        )
    }

    public func applyInstall(_ plan: LaunchAgentPlan, confirmed: Bool, load: Bool) throws -> LaunchAgentResult {
        if plan.action == .noChanges {
            if load { try loadAgent(plistPath: plan.plistPath) }
            return LaunchAgentResult(action: .noChanges, plistPath: plan.plistPath, backupPath: nil, loaded: load)
        }
        guard plan.action == .install, confirmed else { throw DaemonError.confirmationRequired }
        let plist = URL(fileURLWithPath: plan.plistPath)
        let current = try? Data(contentsOf: plist)
        guard current.map(ContentHash.sha256) == plan.existingSHA256 else { throw DaemonError.stalePlan }
        if let current, let backupPath = plan.backupPath {
            try SecureFileSystem.writePrivate(current, to: URL(fileURLWithPath: backupPath))
        }
        guard let content = plan.plistContent else { throw DaemonError.stalePlan }
        try SecureFileSystem.writePrivate(Data(content.utf8), to: plist)
        if load { try loadAgent(plistPath: plist.path) }
        return LaunchAgentResult(
            action: .install,
            plistPath: plist.path,
            backupPath: plan.backupPath,
            loaded: load
        )
    }

    public func applyUninstall(_ plan: LaunchAgentPlan, confirmed: Bool) throws -> LaunchAgentResult {
        guard plan.action == .uninstall, confirmed else { throw DaemonError.confirmationRequired }
        let plist = URL(fileURLWithPath: plan.plistPath)
        let current = try Data(contentsOf: plist)
        guard ContentHash.sha256(current) == plan.existingSHA256 else { throw DaemonError.stalePlan }
        _ = try? processRunner.run(
            executable: launchctlExecutable,
            arguments: ["bootout", "gui/\(userID)/\(Self.label)"],
            check: false
        )
        let backup = URL(fileURLWithPath: plan.backupPath!)
        try SecureFileSystem.writePrivate(current, to: backup)
        try fileManager.removeItem(at: plist)
        return LaunchAgentResult(action: .uninstall, plistPath: plist.path, backupPath: backup.path, loaded: false)
    }

    private func loadAgent(plistPath: String) throws {
        _ = try? processRunner.run(
            executable: launchctlExecutable,
            arguments: ["bootout", "gui/\(userID)/\(Self.label)"],
            check: false
        )
        _ = try processRunner.run(
            executable: launchctlExecutable,
            arguments: ["bootstrap", "gui/\(userID)", plistPath]
        )
        _ = try processRunner.run(
            executable: launchctlExecutable,
            arguments: ["kickstart", "-k", "gui/\(userID)/\(Self.label)"]
        )
    }

    private func plistURL() -> URL {
        homeDirectory.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    private func plistContent(
        executable: String,
        configuration: String,
        interval: TimeInterval,
        timeout: TimeInterval,
        stateDirectory: URL
    ) -> String {
        let stdout = stateDirectory.appendingPathComponent("daemon.stdout.log").path
        let stderr = stateDirectory.appendingPathComponent("daemon.stderr.log").path
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>\(Self.label)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(xml(executable))</string>
            <string>daemon</string><string>run</string>
            <string>--config</string><string>\(xml(configuration))</string>
            <string>--interval</string><string>\(interval)</string>
            <string>--timeout</string><string>\(timeout)</string>
          </array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><true/>
          <key>ProcessType</key><string>Background</string>
          <key>StandardOutPath</key><string>\(xml(stdout))</string>
          <key>StandardErrorPath</key><string>\(xml(stderr))</string>
        </dict>
        </plist>
        """ + "\n"
    }

    private func xml(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private extension ContentHash {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
