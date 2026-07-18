import Darwin
import Foundation

public struct DashboardDevice: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var kind: DeviceConfiguration.Kind
    public var state: String
    public var indexedThreads: Int
    public var issue: String?

    public init(
        name: String,
        kind: DeviceConfiguration.Kind,
        state: String,
        indexedThreads: Int,
        issue: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.state = state
        self.indexedThreads = indexedThreads
        self.issue = issue
    }

    public var id: String { name }
}

public struct DashboardThread: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var device: String
    public var title: String
    public var projectIdentity: String
    public var workingDirectory: String
    public var updatedAt: Date
    public var archived: Bool

    public init(
        id: String,
        device: String,
        title: String,
        projectIdentity: String,
        workingDirectory: String,
        updatedAt: Date,
        archived: Bool
    ) {
        self.id = id
        self.device = device
        self.title = title
        self.projectIdentity = projectIdentity
        self.workingDirectory = workingDirectory
        self.updatedAt = updatedAt
        self.archived = archived
    }
}

public struct DashboardProject: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    public var activeThreads: Int
    public var archivedThreads: Int
    public var devices: [String]
    public var updatedAt: Date

    public init(
        id: String,
        name: String,
        path: String,
        activeThreads: Int,
        archivedThreads: Int,
        devices: [String],
        updatedAt: Date
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.activeThreads = activeThreads
        self.archivedThreads = archivedThreads
        self.devices = devices
        self.updatedAt = updatedAt
    }
}

public struct DashboardHandoff: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var status: ProjectHandoffStatus
    public var projectIdentity: String
    public var sourceDevice: String
    public var targetDevice: String
    public var createdAt: Date
    public var completedAt: Date?
    public var error: String?

    public init(record: ProjectHandoffRecord) {
        id = record.handoffID
        status = record.status
        projectIdentity = record.projectIdentity
        sourceDevice = record.sourceDevice
        targetDevice = record.targetDevice
        createdAt = record.createdAt
        completedAt = record.completedAt
        error = record.error
    }
}

public struct DashboardDaemon: Codable, Equatable, Sendable {
    public var running: Bool
    public var cycle: Int
    public var lastCycleCompletedAt: Date
    public var nextCycleAt: Date?
    public var lastError: String?

    public init(status: DaemonStatus) {
        running = status.nextCycleAt != nil && kill(status.processID, 0) == 0
        cycle = status.cycle
        lastCycleCompletedAt = status.lastCycleCompletedAt
        nextCycleAt = status.nextCycleAt
        lastError = status.lastError
    }
}

public struct DashboardSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var indexedAt: Date
    public var indexedThreads: Int
    public var healthy: Bool
    public var issues: [String]
    public var devices: [DashboardDevice]
    public var recentThreads: [DashboardThread]
    public var projects: [DashboardProject]
    public var recentHandoffs: [DashboardHandoff]
    public var daemon: DashboardDaemon?

    public init(
        generatedAt: Date,
        indexedAt: Date,
        indexedThreads: Int? = nil,
        healthy: Bool,
        issues: [String],
        devices: [DashboardDevice],
        recentThreads: [DashboardThread],
        projects: [DashboardProject],
        recentHandoffs: [DashboardHandoff],
        daemon: DashboardDaemon?
    ) {
        self.generatedAt = generatedAt
        self.indexedAt = indexedAt
        self.indexedThreads = indexedThreads ?? devices.reduce(0) { $0 + $1.indexedThreads }
        self.healthy = healthy
        self.issues = issues
        self.devices = devices
        self.recentThreads = recentThreads
        self.projects = projects
        self.recentHandoffs = recentHandoffs
        self.daemon = daemon
    }

}

public struct DashboardService {
    private let indexStore: ThreadIndexStore
    private let pathMappingStore: ProjectPathMappingStore
    private let handoffStore: ProjectHandoffRecordStore
    private let daemonService: DaemonService
    private let searchService: ThreadSearchService

    public init(
        indexStore: ThreadIndexStore = ThreadIndexStore(),
        pathMappingStore: ProjectPathMappingStore = ProjectPathMappingStore(),
        handoffStore: ProjectHandoffRecordStore = ProjectHandoffRecordStore(),
        daemonService: DaemonService = DaemonService(),
        searchService: ThreadSearchService = ThreadSearchService()
    ) {
        self.indexStore = indexStore
        self.pathMappingStore = pathMappingStore
        self.handoffStore = handoffStore
        self.daemonService = daemonService
        self.searchService = searchService
    }

    public func snapshot(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        now: Date = Date()
    ) throws -> DashboardSnapshot {
        let index = try indexStore.load(configuration: configuration, baseURL: baseURL)
        let mappings = try pathMappingStore.load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        let groups = searchService.groups(index: index, projectPathMappings: mappings)
        let daemonStatus = try? daemonService.loadStatus(configuration: configuration, baseURL: baseURL)
        let handoffs = (try? handoffStore.list(configuration: configuration, baseURL: baseURL)) ?? []

        let daemonIssues = daemonStatus?.issues.map { "\($0.device): \($0.message)" } ?? []
        let issues = daemonIssues + (daemonStatus?.lastError.map { [$0] } ?? [])
        let projectByThread = Dictionary(
            uniqueKeysWithValues: groups.flatMap { group in
                group.threads.map { (threadKey($0), group.projectIdentity) }
            }
        )
        let sortedThreads = index.threads.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            if $0.device != $1.device { return $0.device < $1.device }
            return $0.id < $1.id
        }
        let recentThreads = sortedThreads.prefix(5).map { thread in
            DashboardThread(
                id: thread.id,
                device: thread.device,
                title: thread.title,
                projectIdentity: projectByThread[threadKey(thread)] ?? thread.cwd,
                workingDirectory: resolvedPath(thread, mappings: mappings),
                updatedAt: thread.updatedAt,
                archived: thread.isArchived
            )
        }
        let projects = groups.prefix(8).map { group in
            let path = group.threads.first.map { resolvedPath($0, mappings: mappings) }
                ?? group.projectIdentity
            return DashboardProject(
                id: group.projectIdentity,
                name: projectName(identity: group.projectIdentity, fallbackPath: path),
                path: path,
                activeThreads: group.activeThreads,
                archivedThreads: group.archivedThreads,
                devices: group.devices,
                updatedAt: group.latestUpdatedAt
            )
        }
        let refreshIssues = (daemonStatus?.issues ?? []).reduce(into: [String: String]()) {
            $0[$1.device] = $1.message
        }
        let devices = configuration.devices.map { device in
            let count = index.threads.filter { $0.device == device.name }.count
            let issue = refreshIssues[device.name]
            let refreshed = daemonStatus?.refreshedDevices.contains(device.name) == true
            return DashboardDevice(
                name: device.name,
                kind: device.kind,
                state: issue != nil ? "Issue" : (refreshed ? "Online" : "Indexed"),
                indexedThreads: count,
                issue: issue
            )
        }
        return DashboardSnapshot(
            generatedAt: now,
            indexedAt: index.generatedAt,
            healthy: issues.isEmpty,
            issues: issues,
            devices: devices,
            recentThreads: recentThreads,
            projects: projects,
            recentHandoffs: handoffs.prefix(5).map(DashboardHandoff.init),
            daemon: daemonStatus.map(DashboardDaemon.init)
        )
    }

    public func search(
        query: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval = 15
    ) throws -> ThreadSearchReport {
        let index = try indexStore.load(configuration: configuration, baseURL: baseURL)
        let mappings = try pathMappingStore.load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        return try searchService.search(
            query: query,
            index: index,
            configuration: configuration,
            projectPathMappings: mappings,
            baseURL: baseURL,
            timeout: timeout
        )
    }

    private func threadKey(_ thread: ThreadRecord) -> String {
        "\(thread.device)\u{0}\(thread.id)"
    }

    private func resolvedPath(_ thread: ThreadRecord, mappings: [ProjectPathMapping]) -> String {
        (try? ProjectPathMappingStore.resolve(
            path: thread.cwd,
            device: thread.device,
            mappings: mappings
        )) ?? thread.cwd
    }

    private func projectName(identity: String, fallbackPath: String) -> String {
        if let url = URL(string: identity), url.scheme != nil {
            return url.deletingPathExtension().lastPathComponent
        }
        let candidate = identity.hasPrefix("/") ? identity : fallbackPath
        let name = URL(fileURLWithPath: candidate).lastPathComponent
        return name.isEmpty ? identity : name
    }
}
