import CryptoKit
import Foundation

public enum ProjectHandoffAction: String, Codable, Sendable {
    case blocked
    case transfer
}

public struct ProjectHandoffPlan: Codable, Equatable, Sendable {
    public var action: ProjectHandoffAction
    public var handoffID: String
    public var sourceThreadID: String
    public var sourceRolloutPath: String
    public var sourceDevice: String
    public var targetDevice: String
    public var projectIdentity: String
    public var sourceRepositoryPath: String
    public var targetRepositoryPath: String
    public var sourceBranch: String
    public var sourceHead: String
    public var sourceUpstream: String
    public var sourceUpstreamHead: String
    public var threadRequiredCommit: String
    public var targetOriginalHead: String
    public var handoffRef: String
    public var handoffBranch: String
    public var targetWorkingDirectory: String
    public var unpushedCommitCount: Int
    public var warnings: [String]
    public var blockers: [String]
    public var requiresConfirmation: Bool

    public init(
        action: ProjectHandoffAction,
        handoffID: String,
        sourceThreadID: String,
        sourceRolloutPath: String,
        sourceDevice: String,
        targetDevice: String,
        projectIdentity: String,
        sourceRepositoryPath: String,
        targetRepositoryPath: String,
        sourceBranch: String,
        sourceHead: String,
        sourceUpstream: String,
        sourceUpstreamHead: String,
        threadRequiredCommit: String,
        targetOriginalHead: String,
        handoffRef: String,
        handoffBranch: String,
        targetWorkingDirectory: String,
        unpushedCommitCount: Int,
        warnings: [String] = [],
        blockers: [String] = [],
        requiresConfirmation: Bool = true
    ) {
        self.action = action
        self.handoffID = handoffID
        self.sourceThreadID = sourceThreadID
        self.sourceRolloutPath = sourceRolloutPath
        self.sourceDevice = sourceDevice
        self.targetDevice = targetDevice
        self.projectIdentity = projectIdentity
        self.sourceRepositoryPath = sourceRepositoryPath
        self.targetRepositoryPath = targetRepositoryPath
        self.sourceBranch = sourceBranch
        self.sourceHead = sourceHead
        self.sourceUpstream = sourceUpstream
        self.sourceUpstreamHead = sourceUpstreamHead
        self.threadRequiredCommit = threadRequiredCommit
        self.targetOriginalHead = targetOriginalHead
        self.handoffRef = handoffRef
        self.handoffBranch = handoffBranch
        self.targetWorkingDirectory = targetWorkingDirectory
        self.unpushedCommitCount = unpushedCommitCount
        self.warnings = warnings
        self.blockers = blockers
        self.requiresConfirmation = requiresConfirmation
    }

    public var readyToApply: Bool { action == .transfer && blockers.isEmpty }
}

public enum ProjectHandoffStatus: String, Codable, Sendable {
    case failed
    case forked
    case projectApplied
    case started
}

public struct ProjectHandoffRecord: Codable, Equatable, Sendable, Identifiable {
    public var handoffID: String
    public var status: ProjectHandoffStatus
    public var sourceThreadID: String
    public var destinationThreadID: String?
    public var forkedFromThreadID: String?
    public var sourceDevice: String
    public var targetDevice: String
    public var projectIdentity: String
    public var sourceBranch: String
    public var sourceHead: String
    public var sourceUpstreamHead: String
    public var targetOriginalHead: String
    public var targetRepositoryPath: String
    public var handoffRef: String
    public var handoffBranch: String
    public var bundleSHA256: String
    public var bundleBytes: Int
    public var createdAt: Date
    public var completedAt: Date?
    public var error: String?

    public init(
        handoffID: String,
        status: ProjectHandoffStatus,
        sourceThreadID: String,
        destinationThreadID: String? = nil,
        forkedFromThreadID: String? = nil,
        sourceDevice: String,
        targetDevice: String,
        projectIdentity: String,
        sourceBranch: String,
        sourceHead: String,
        sourceUpstreamHead: String,
        targetOriginalHead: String,
        targetRepositoryPath: String,
        handoffRef: String,
        handoffBranch: String,
        bundleSHA256: String,
        bundleBytes: Int,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        error: String? = nil
    ) {
        self.handoffID = handoffID
        self.status = status
        self.sourceThreadID = sourceThreadID
        self.destinationThreadID = destinationThreadID
        self.forkedFromThreadID = forkedFromThreadID
        self.sourceDevice = sourceDevice
        self.targetDevice = targetDevice
        self.projectIdentity = projectIdentity
        self.sourceBranch = sourceBranch
        self.sourceHead = sourceHead
        self.sourceUpstreamHead = sourceUpstreamHead
        self.targetOriginalHead = targetOriginalHead
        self.targetRepositoryPath = targetRepositoryPath
        self.handoffRef = handoffRef
        self.handoffBranch = handoffBranch
        self.bundleSHA256 = bundleSHA256
        self.bundleBytes = bundleBytes
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.error = error
    }

    public var id: String { handoffID }
}

public enum ProjectHandoffError: Error, CustomStringConvertible {
    case confirmationRequired
    case planBlocked([String])
    case invalidRemoteOutput(String)
    case bundleCreationFailed(String)
    case bundleVerificationFailed(String)
    case threadForkFailed(String)
    case recordNotFound(String)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "handoff changes the target repository and creates a Codex fork; pass --apply --confirm after reviewing the plan"
        case .planBlocked(let blockers):
            return "handoff plan is blocked:\n- \(blockers.joined(separator: "\n- "))"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid handoff output"
        case .bundleCreationFailed(let message):
            return "Git bundle creation failed: \(message)"
        case .bundleVerificationFailed(let message):
            return "Git bundle verification failed: \(message)"
        case .threadForkFailed(let message):
            return "Codex thread fork failed: \(message)"
        case .recordNotFound(let id):
            return "handoff record not found: \(id)"
        }
    }
}

public struct ProjectHandoffPlanner {
    public init() {}

    public func plan(
        threadID: String,
        targetDevice: String,
        index: ThreadIndex,
        configuration: SyncCodexConfiguration,
        projectStatus: ProjectStatusReport
    ) throws -> ProjectHandoffPlan {
        let matches = index.threads.filter { $0.id == threadID }
        guard let thread = matches.first else { throw ResumeError.threadNotFound(threadID) }
        guard matches.count == 1 else { throw ResumeError.duplicateThread(threadID) }
        guard configuration.devices.contains(where: { $0.name == thread.device }) else {
            throw ResumeError.deviceNotFound(thread.device)
        }
        guard configuration.devices.contains(where: { $0.name == targetDevice }) else {
            throw ResumeError.deviceNotFound(targetDevice)
        }

        let sourceRepositories = projectStatus.devices
            .first(where: { $0.device == thread.device })?.repositories ?? []
        let expectedIdentity = thread.gitRepositoryURL.flatMap(ProjectIdentity.normalizedRemoteURL)
        let source = expectedIdentity.flatMap { identity in
            sourceRepositories.first(where: { $0.identity == identity })
        } ?? sourceRepositories.first(where: { isSamePathOrDescendant(thread.cwd, of: $0.path) })
        guard let source else {
            throw ProjectSyncError.sourceProjectNotFound(
                project: expectedIdentity ?? thread.cwd,
                device: thread.device
            )
        }
        let identity = expectedIdentity ?? source.identity
        let targetRepositories = projectStatus.devices
            .first(where: { $0.device == targetDevice })?.repositories ?? []
        let target = targetRepositories.first(where: { $0.identity == identity })

        var blockers: [String] = []
        var warnings: [String] = []
        if thread.device == targetDevice { blockers.append("source and target devices must differ") }
        if source.identity != identity {
            blockers.append("source project identity mismatch: expected \(identity), found \(source.identity)")
        }
        if !source.workingTree.isClean { blockers.append("source working tree is dirty") }
        if source.workingTree.stashes > 0 { blockers.append("source stash is not empty") }
        guard
            let sourceBranch = source.branch,
            let sourceHead = source.head,
            let sourceUpstream = source.upstream,
            let sourceUpstreamHead = source.upstreamHead,
            let requiredCommit = thread.gitCommit
        else {
            blockers.append("source requires an attached branch, HEAD, upstream, upstream HEAD, and thread commit")
            return placeholderPlan(
                thread: thread,
                targetDevice: targetDevice,
                identity: identity,
                source: source,
                target: target,
                blockers: blockers
            )
        }
        let ahead = source.ahead ?? 0
        let behind = source.behind ?? 0
        if ahead <= 0 { blockers.append("source has no unpushed commits to bundle") }
        if behind > 0 { blockers.append("source branch has diverged from or is behind its upstream") }
        if source.aheadCommits?.contains(requiredCommit) != true, requiredCommit != sourceUpstreamHead {
            warnings.append("thread commit is older than the unpushed range; target availability will be verified after bundle fetch")
        }
        guard let target else {
            blockers.append("target is missing the canonical project; run projects sync before handoff")
            return completePlan(
                thread: thread,
                targetDevice: targetDevice,
                identity: identity,
                source: source,
                sourceBranch: sourceBranch,
                sourceHead: sourceHead,
                sourceUpstream: sourceUpstream,
                sourceUpstreamHead: sourceUpstreamHead,
                requiredCommit: requiredCommit,
                target: nil,
                ahead: ahead,
                warnings: warnings,
                blockers: blockers
            )
        }
        if !target.workingTree.isClean { blockers.append("target working tree is dirty") }
        if target.workingTree.stashes > 0 { blockers.append("target stash is not empty") }
        if target.branch != sourceBranch {
            blockers.append("target branch mismatch: expected \(sourceBranch), found \(target.branch ?? "detached HEAD")")
        }
        if target.head != sourceUpstreamHead {
            blockers.append(
                "target must be at source upstream HEAD \(sourceUpstreamHead); found \(target.head ?? "no HEAD")"
            )
        }
        return completePlan(
            thread: thread,
            targetDevice: targetDevice,
            identity: identity,
            source: source,
            sourceBranch: sourceBranch,
            sourceHead: sourceHead,
            sourceUpstream: sourceUpstream,
            sourceUpstreamHead: sourceUpstreamHead,
            requiredCommit: requiredCommit,
            target: target,
            ahead: ahead,
            warnings: warnings,
            blockers: blockers
        )
    }

    private func completePlan(
        thread: ThreadRecord,
        targetDevice: String,
        identity: String,
        source: ProjectRepositorySnapshot,
        sourceBranch: String,
        sourceHead: String,
        sourceUpstream: String,
        sourceUpstreamHead: String,
        requiredCommit: String,
        target: ProjectRepositorySnapshot?,
        ahead: Int,
        warnings: [String],
        blockers: [String]
    ) -> ProjectHandoffPlan {
        let id = handoffID(threadID: thread.id, targetDevice: targetDevice, sourceHead: sourceHead)
        return ProjectHandoffPlan(
            action: blockers.isEmpty ? .transfer : .blocked,
            handoffID: id,
            sourceThreadID: thread.id,
            sourceRolloutPath: thread.sourceFile,
            sourceDevice: thread.device,
            targetDevice: targetDevice,
            projectIdentity: identity,
            sourceRepositoryPath: source.path,
            targetRepositoryPath: target?.path ?? "",
            sourceBranch: sourceBranch,
            sourceHead: sourceHead,
            sourceUpstream: sourceUpstream,
            sourceUpstreamHead: sourceUpstreamHead,
            threadRequiredCommit: requiredCommit,
            targetOriginalHead: target?.head ?? "",
            handoffRef: "refs/sync-codex/handoffs/\(id)",
            handoffBranch: "sync-codex/handoff/\(id)",
            targetWorkingDirectory: target?.path ?? "",
            unpushedCommitCount: ahead,
            warnings: warnings,
            blockers: blockers
        )
    }

    private func placeholderPlan(
        thread: ThreadRecord,
        targetDevice: String,
        identity: String,
        source: ProjectRepositorySnapshot,
        target: ProjectRepositorySnapshot?,
        blockers: [String]
    ) -> ProjectHandoffPlan {
        completePlan(
            thread: thread,
            targetDevice: targetDevice,
            identity: identity,
            source: source,
            sourceBranch: source.branch ?? "",
            sourceHead: source.head ?? "",
            sourceUpstream: source.upstream ?? "",
            sourceUpstreamHead: source.upstreamHead ?? "",
            requiredCommit: thread.gitCommit ?? "",
            target: target,
            ahead: source.ahead ?? 0,
            warnings: [],
            blockers: blockers
        )
    }

    private func handoffID(threadID: String, targetDevice: String, sourceHead: String) -> String {
        let digest = SHA256.hash(data: Data("\(threadID)\u{0}\(targetDevice)\u{0}\(sourceHead)".utf8))
        return digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private func isSamePathOrDescendant(_ path: String, of root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
}

public struct ProjectHandoffRecordStore {
    public init() {}

    public func save(
        _ record: ProjectHandoffRecord,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(record),
            to: recordURL(record.handoffID, configuration: configuration, baseURL: baseURL)
        )
    }

    public func load(
        _ handoffID: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> ProjectHandoffRecord {
        let url = recordURL(handoffID, configuration: configuration, baseURL: baseURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ProjectHandoffError.recordNotFound(handoffID)
        }
        return try Serialization.decoder().decode(ProjectHandoffRecord.self, from: Data(contentsOf: url))
    }

    public func list(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> [ProjectHandoffRecord] {
        let directory = recordsDirectory(configuration: configuration, baseURL: baseURL)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return try urls
            .filter { $0.pathExtension == "json" }
            .map { try Serialization.decoder().decode(ProjectHandoffRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func recordURL(
        _ handoffID: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        recordsDirectory(configuration: configuration, baseURL: baseURL)
            .appendingPathComponent("\(handoffID).json")
    }

    private func recordsDirectory(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("handoffs", isDirectory: true)
    }
}
