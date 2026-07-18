import Foundation

public enum ProjectSyncAction: String, Codable, Sendable {
    case blocked
    case clone
    case fastForward
    case noChanges
}

public struct ProjectClonePreflight: Codable, Equatable, Sendable {
    public var cloneRoot: String
    public var destinationPath: String
    public var cloneRootExists: Bool
    public var cloneRootWritable: Bool
    public var destinationAvailable: Bool
    public var credentialsAvailable: Bool
    public var branchAvailable: Bool
    public var remoteHead: String?
    public var expectedCommitAvailable: Bool
    public var issues: [String]

    public init(
        cloneRoot: String,
        destinationPath: String,
        cloneRootExists: Bool,
        cloneRootWritable: Bool,
        destinationAvailable: Bool,
        credentialsAvailable: Bool,
        branchAvailable: Bool,
        remoteHead: String? = nil,
        expectedCommitAvailable: Bool,
        issues: [String] = []
    ) {
        self.cloneRoot = cloneRoot
        self.destinationPath = destinationPath
        self.cloneRootExists = cloneRootExists
        self.cloneRootWritable = cloneRootWritable
        self.destinationAvailable = destinationAvailable
        self.credentialsAvailable = credentialsAvailable
        self.branchAvailable = branchAvailable
        self.remoteHead = remoteHead
        self.expectedCommitAvailable = expectedCommitAvailable
        self.issues = issues
    }

    public var ready: Bool { issues.isEmpty }
}

public struct ProjectFastForwardPreflight: Codable, Equatable, Sendable {
    public var repositoryPath: String
    public var credentialsAvailable: Bool
    public var branchAvailable: Bool
    public var remoteHead: String?
    public var identityMatches: Bool
    public var branchMatches: Bool
    public var currentHeadMatches: Bool
    public var workingTreeClean: Bool
    public var stashEmpty: Bool
    public var expectedCommitPresent: Bool
    public var ancestryVerified: Bool
    public var issues: [String]

    public init(
        repositoryPath: String,
        credentialsAvailable: Bool,
        branchAvailable: Bool,
        remoteHead: String? = nil,
        identityMatches: Bool,
        branchMatches: Bool,
        currentHeadMatches: Bool,
        workingTreeClean: Bool,
        stashEmpty: Bool,
        expectedCommitPresent: Bool,
        ancestryVerified: Bool,
        issues: [String] = []
    ) {
        self.repositoryPath = repositoryPath
        self.credentialsAvailable = credentialsAvailable
        self.branchAvailable = branchAvailable
        self.remoteHead = remoteHead
        self.identityMatches = identityMatches
        self.branchMatches = branchMatches
        self.currentHeadMatches = currentHeadMatches
        self.workingTreeClean = workingTreeClean
        self.stashEmpty = stashEmpty
        self.expectedCommitPresent = expectedCommitPresent
        self.ancestryVerified = ancestryVerified
        self.issues = issues
    }

    public var ready: Bool { issues.isEmpty }
}

public struct ProjectSyncPlan: Codable, Equatable, Sendable {
    public var action: ProjectSyncAction
    public var project: String
    public var sourceDevice: String
    public var targetDevice: String
    public var sourcePath: String?
    public var destinationPath: String?
    public var remoteURL: String?
    public var branch: String?
    public var expectedHead: String?
    public var targetCurrentHead: String?
    public var preflight: ProjectClonePreflight?
    public var fastForwardPreflight: ProjectFastForwardPreflight?
    public var warnings: [String]
    public var blockers: [String]
    public var requiresConfirmation: Bool

    public init(
        action: ProjectSyncAction,
        project: String,
        sourceDevice: String,
        targetDevice: String,
        sourcePath: String? = nil,
        destinationPath: String? = nil,
        remoteURL: String? = nil,
        branch: String? = nil,
        expectedHead: String? = nil,
        targetCurrentHead: String? = nil,
        preflight: ProjectClonePreflight? = nil,
        fastForwardPreflight: ProjectFastForwardPreflight? = nil,
        warnings: [String] = [],
        blockers: [String] = [],
        requiresConfirmation: Bool = false
    ) {
        self.action = action
        self.project = project
        self.sourceDevice = sourceDevice
        self.targetDevice = targetDevice
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.remoteURL = remoteURL
        self.branch = branch
        self.expectedHead = expectedHead
        self.targetCurrentHead = targetCurrentHead
        self.preflight = preflight
        self.fastForwardPreflight = fastForwardPreflight
        self.warnings = warnings
        self.blockers = blockers
        self.requiresConfirmation = requiresConfirmation
    }

    public var readyToApply: Bool {
        guard blockers.isEmpty else { return false }
        switch action {
        case .clone:
            return preflight?.ready == true
        case .fastForward:
            return fastForwardPreflight?.ready == true
        case .blocked, .noChanges:
            return false
        }
    }
}

public enum ProjectSyncError: Error, CustomStringConvertible {
    case deviceNotFound(String)
    case sourceProjectNotFound(project: String, device: String)
    case confirmationRequired
    case planBlocked([String])
    case invalidDestination(String)
    case invalidRepositoryPath(String)
    case preflightFailed([String])
    case invalidRemoteOutput(String)
    case cloneVerificationFailed(String)
    case fastForwardVerificationFailed(String)

    public var description: String {
        switch self {
        case .deviceNotFound(let device):
            return "project sync device not found: \(device)"
        case .sourceProjectNotFound(let project, let device):
            return "project '\(project)' was not found on source device '\(device)'"
        case .confirmationRequired:
            return "project sync changes repository state; pass both --apply and --confirm after reviewing the plan"
        case .planBlocked(let blockers):
            return "project sync plan is blocked:\n- \(blockers.joined(separator: "\n- "))"
        case .invalidDestination(let path):
            return "clone destination must be an absolute path or start with '~/' on the target device: \(path)"
        case .invalidRepositoryPath(let path):
            return "repository path must be absolute or start with '~/' on the target device: \(path)"
        case .preflightFailed(let issues):
            return "project sync preflight failed:\n- \(issues.joined(separator: "\n- "))"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid project sync output"
        case .cloneVerificationFailed(let message):
            return "project was cloned but verification failed; the destination was left in place for inspection: \(message)"
        case .fastForwardVerificationFailed(let message):
            return "project fast-forward verification failed: \(message)"
        }
    }
}

public struct ProjectSyncPlanner {
    public init() {}

    public func plan(
        project: String,
        sourceDevice: String,
        targetDevice: String,
        requestedDestination: String?,
        configuration: SyncCodexConfiguration,
        report: ProjectStatusReport
    ) throws -> ProjectSyncPlan {
        guard configuration.devices.contains(where: { $0.name == sourceDevice }) else {
            throw ProjectSyncError.deviceNotFound(sourceDevice)
        }
        guard let target = configuration.devices.first(where: { $0.name == targetDevice }) else {
            throw ProjectSyncError.deviceNotFound(targetDevice)
        }
        guard let source = report.devices
            .first(where: { $0.device == sourceDevice })?
            .repositories
            .first(where: { $0.identity == project })
        else {
            throw ProjectSyncError.sourceProjectNotFound(project: project, device: sourceDevice)
        }

        var warnings: [String] = []
        var blockers: [String] = []
        if source.workingTree.isClean == false {
            warnings.append("source working tree changes are not included in project sync")
        }
        if let ahead = source.ahead, ahead > 0 {
            warnings.append(
                "source has \(ahead) commit(s) not present in its recorded upstream; "
                    + "preflight must prove the source HEAD exists on the canonical remote"
            )
        }
        if let issues = report.devices.first(where: { $0.device == targetDevice })?.issues,
           !issues.isEmpty {
            blockers.append(contentsOf: issues.map { "target scan issue: \($0.message)" })
        }

        let targetRepositories = report.devices
            .first(where: { $0.device == targetDevice })?
            .repositories ?? []
        if let mismatch = targetRepositories.first(where: {
            projectLeaf($0.identity).lowercased() == projectLeaf(project).lowercased()
                && $0.identity != project
        }) {
            blockers.append(
                "target repository remote mismatch at \(mismatch.path): "
                    + "expected \(project), found \(mismatch.identity)"
            )
            return blockedPlan(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                warnings: warnings,
                blockers: blockers
            )
        }

        if let existing = targetRepositories.first(where: { $0.identity == project }) {
            return planExistingRepository(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: existing,
                warnings: warnings,
                blockers: blockers
            )
        }

        guard let remoteURL = source.remoteURL else {
            blockers.append("source repository has no canonical remote URL")
            return blockedPlan(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard let branch = source.branch else {
            blockers.append("source repository is in detached HEAD state")
            return blockedPlan(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard source.head != nil else {
            blockers.append("source repository has no commit to clone")
            return blockedPlan(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                warnings: warnings,
                blockers: blockers
            )
        }

        let destination: String?
        if let requestedDestination {
            destination = requestedDestination
        } else if let roots = target.projectRoots, roots.count == 1, let root = roots.first {
            destination = (root as NSString).appendingPathComponent(projectLeaf(project))
        } else {
            destination = nil
            blockers.append(
                "target device must have exactly one projectRoots entry or receive an explicit --destination"
            )
        }

        return ProjectSyncPlan(
            action: blockers.isEmpty ? .clone : .blocked,
            project: project,
            sourceDevice: sourceDevice,
            targetDevice: targetDevice,
            sourcePath: source.path,
            destinationPath: destination,
            remoteURL: remoteURL,
            branch: branch,
            expectedHead: source.head,
            warnings: warnings,
            blockers: blockers,
            requiresConfirmation: true
        )
    }

    private func blockedPlan(
        project: String,
        sourceDevice: String,
        targetDevice: String,
        source: ProjectRepositorySnapshot,
        warnings: [String],
        blockers: [String]
    ) -> ProjectSyncPlan {
        ProjectSyncPlan(
            action: .blocked,
            project: project,
            sourceDevice: sourceDevice,
            targetDevice: targetDevice,
            sourcePath: source.path,
            remoteURL: source.remoteURL,
            branch: source.branch,
            expectedHead: source.head,
            warnings: warnings,
            blockers: blockers
        )
    }

    private func planExistingRepository(
        project: String,
        sourceDevice: String,
        targetDevice: String,
        source: ProjectRepositorySnapshot,
        target: ProjectRepositorySnapshot,
        warnings: [String],
        blockers initialBlockers: [String]
    ) -> ProjectSyncPlan {
        var blockers = initialBlockers
        if !target.workingTree.isClean {
            blockers.append("target working tree is dirty at \(target.path)")
        }
        if target.workingTree.stashes > 0 {
            blockers.append("target has \(target.workingTree.stashes) stash entry or entries")
        }
        guard let sourceRemote = source.remoteURL else {
            blockers.append("source repository has no canonical remote URL")
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard let sourceBranch = source.branch, let sourceHead = source.head else {
            blockers.append("source repository must have an attached branch and commit")
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard target.branch == sourceBranch else {
            blockers.append(
                "target branch mismatch: expected \(sourceBranch), found \(target.branch ?? "detached HEAD")"
            )
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard let targetHead = target.head else {
            blockers.append("target repository has no HEAD commit")
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        guard blockers.isEmpty else {
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        if targetHead == sourceHead {
            return existingPlan(
                action: .noChanges,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: []
            )
        }
        guard target.upstream != nil else {
            blockers.append("target branch has no upstream")
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        let ahead = target.ahead ?? 0
        let behind = target.behind ?? 0
        guard ahead == 0, behind > 0 else {
            if ahead > 0, behind > 0 {
                blockers.append("target branch has diverged from its upstream")
            } else if ahead > 0 {
                blockers.append("target has local commits that are not on its upstream")
            } else {
                blockers.append("target is not known to be behind its upstream")
            }
            return existingPlan(
                action: .blocked,
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                source: source,
                target: target,
                warnings: warnings,
                blockers: blockers
            )
        }
        return ProjectSyncPlan(
            action: .fastForward,
            project: project,
            sourceDevice: sourceDevice,
            targetDevice: targetDevice,
            sourcePath: source.path,
            destinationPath: target.path,
            remoteURL: sourceRemote,
            branch: sourceBranch,
            expectedHead: sourceHead,
            targetCurrentHead: targetHead,
            warnings: warnings,
            requiresConfirmation: true
        )
    }

    private func existingPlan(
        action: ProjectSyncAction,
        project: String,
        sourceDevice: String,
        targetDevice: String,
        source: ProjectRepositorySnapshot,
        target: ProjectRepositorySnapshot,
        warnings: [String],
        blockers: [String]
    ) -> ProjectSyncPlan {
        ProjectSyncPlan(
            action: action,
            project: project,
            sourceDevice: sourceDevice,
            targetDevice: targetDevice,
            sourcePath: source.path,
            destinationPath: target.path,
            remoteURL: source.remoteURL,
            branch: source.branch,
            expectedHead: source.head,
            targetCurrentHead: target.head,
            warnings: warnings,
            blockers: blockers,
            requiresConfirmation: action == .fastForward
        )
    }

    private func projectLeaf(_ identity: String) -> String {
        identity.split(separator: "/").last.map(String.init) ?? "project"
    }
}

public struct ProjectCloneService {
    private let fileManager: FileManager
    private let processRunner: ProcessRunner
    private let gitExecutable: String

    public init(
        fileManager: FileManager = .default,
        processRunner: ProcessRunner = ProcessRunner(),
        gitExecutable: String = "/usr/bin/git"
    ) {
        self.fileManager = fileManager
        self.processRunner = processRunner
        self.gitExecutable = gitExecutable
    }

    public func preflight(
        remoteURL: String,
        destinationPath: String,
        branch: String,
        expectedHead: String,
        baseURL: URL
    ) throws -> ProjectClonePreflight {
        let destination = try expandedAbsoluteURL(path: destinationPath, baseURL: baseURL)
        let cloneRoot = destination.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        let rootExists = fileManager.fileExists(atPath: cloneRoot.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        let rootWritable = rootExists && fileManager.isWritableFile(atPath: cloneRoot.path)
        let destinationAvailable = !fileManager.fileExists(atPath: destination.path)
        var issues: [String] = []
        if !rootExists { issues.append("clone root does not exist: \(cloneRoot.path)") }
        if rootExists, !rootWritable { issues.append("clone root is not writable: \(cloneRoot.path)") }
        if !destinationAvailable { issues.append("clone destination already exists: \(destination.path)") }

        let remoteResult = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "--no-optional-locks", "ls-remote", "--exit-code", remoteURL,
                "refs/heads/\(branch)",
            ],
            check: false
        )
        let remoteHead = remoteResult.exitCode == 0
            ? firstField(remoteResult.stdout)
            : nil
        let credentialsAvailable = remoteResult.exitCode == 0 || remoteResult.exitCode == 2
        let branchAvailable = remoteHead != nil
        if !credentialsAvailable {
            let message = String(data: remoteResult.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            issues.append(
                "cannot read branch '\(branch)' from canonical remote"
                    + (message?.isEmpty == false ? ": \(message!)" : "")
            )
        }
        if credentialsAvailable, !branchAvailable {
            issues.append("branch '\(branch)' does not exist on the canonical remote")
        }
        let expectedCommitAvailable = remoteHead == expectedHead
        if branchAvailable, !expectedCommitAvailable {
            issues.append(
                "canonical remote branch HEAD is \(remoteHead ?? "missing"), "
                    + "but source HEAD is \(expectedHead); unpushed or stale commits cannot be cloned"
            )
        }

        return ProjectClonePreflight(
            cloneRoot: cloneRoot.path,
            destinationPath: destination.path,
            cloneRootExists: rootExists,
            cloneRootWritable: rootWritable,
            destinationAvailable: destinationAvailable,
            credentialsAvailable: credentialsAvailable,
            branchAvailable: branchAvailable,
            remoteHead: remoteHead,
            expectedCommitAvailable: expectedCommitAvailable,
            issues: issues
        )
    }

    public func apply(
        remoteURL: String,
        destinationPath: String,
        branch: String,
        expectedHead: String,
        device: String,
        baseURL: URL,
        confirmed: Bool
    ) throws -> ProjectRepositorySnapshot {
        guard confirmed else { throw ProjectSyncError.confirmationRequired }
        let preflight = try preflight(
            remoteURL: remoteURL,
            destinationPath: destinationPath,
            branch: branch,
            expectedHead: expectedHead,
            baseURL: baseURL
        )
        guard preflight.ready else { throw ProjectSyncError.preflightFailed(preflight.issues) }

        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "clone", "--branch", branch, "--single-branch", "--",
                remoteURL, preflight.destinationPath,
            ]
        )
        let snapshot = try GitRepositoryInspector(
            processRunner: processRunner,
            gitExecutable: gitExecutable
        ).inspect(
            repositoryRoot: URL(fileURLWithPath: preflight.destinationPath),
            device: device
        )
        guard snapshot.branch == branch else {
            throw ProjectSyncError.cloneVerificationFailed(
                "expected branch \(branch), found \(snapshot.branch ?? "detached HEAD")"
            )
        }
        guard snapshot.head == expectedHead else {
            throw ProjectSyncError.cloneVerificationFailed(
                "expected commit \(expectedHead), found \(snapshot.head ?? "no HEAD")"
            )
        }
        guard ProjectIdentity.normalizedRemoteURL(remoteURL) == snapshot.identity else {
            throw ProjectSyncError.cloneVerificationFailed(
                "expected identity \(ProjectIdentity.normalizedRemoteURL(remoteURL) ?? remoteURL), "
                    + "found \(snapshot.identity)"
            )
        }
        return snapshot
    }

    private func expandedAbsoluteURL(path: String, baseURL: URL) throws -> URL {
        guard path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else {
            throw ProjectSyncError.invalidDestination(path)
        }
        return URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
    }

    private func firstField(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
    }
}

public struct ProjectFastForwardService {
    private let processRunner: ProcessRunner
    private let gitExecutable: String

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        gitExecutable: String = "/usr/bin/git"
    ) {
        self.processRunner = processRunner
        self.gitExecutable = gitExecutable
    }

    public func preflight(
        repositoryPath: String,
        expectedIdentity: String,
        remoteURL: String,
        branch: String,
        currentHead: String,
        expectedHead: String,
        device: String,
        baseURL: URL
    ) throws -> ProjectFastForwardPreflight {
        let repository = try expandedAbsoluteURL(path: repositoryPath, baseURL: baseURL)
        let snapshot = try GitRepositoryInspector(
            processRunner: processRunner,
            gitExecutable: gitExecutable
        ).inspect(repositoryRoot: repository, device: device)
        let identityMatches = snapshot.identity == expectedIdentity
        let branchMatches = snapshot.branch == branch
        let currentHeadMatches = snapshot.head == currentHead
        let workingTreeClean = snapshot.workingTree.isClean
        let stashEmpty = snapshot.workingTree.stashes == 0
        var issues: [String] = []
        if !identityMatches {
            issues.append("target remote identity changed: expected \(expectedIdentity), found \(snapshot.identity)")
        }
        if !branchMatches {
            issues.append("target branch changed: expected \(branch), found \(snapshot.branch ?? "detached HEAD")")
        }
        if !currentHeadMatches {
            issues.append("target HEAD changed since the plan: expected \(currentHead), found \(snapshot.head ?? "no HEAD")")
        }
        if !workingTreeClean { issues.append("target working tree is dirty") }
        if !stashEmpty { issues.append("target stash is not empty") }

        let remoteResult = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "--no-optional-locks", "ls-remote", "--exit-code", remoteURL,
                "refs/heads/\(branch)",
            ],
            check: false
        )
        let remoteHead = remoteResult.exitCode == 0 ? firstField(remoteResult.stdout) : nil
        let credentialsAvailable = remoteResult.exitCode == 0 || remoteResult.exitCode == 2
        let branchAvailable = remoteHead != nil
        if !credentialsAvailable {
            issues.append("canonical remote credentials are unavailable")
        } else if !branchAvailable {
            issues.append("branch '\(branch)' does not exist on the canonical remote")
        } else if remoteHead != expectedHead {
            issues.append(
                "canonical remote branch HEAD changed: expected \(expectedHead), found \(remoteHead!)"
            )
        }

        let expectedCommitPresent = gitExitCode(
            ["cat-file", "-e", "\(expectedHead)^{commit}"],
            in: repository
        ) == 0
        let ancestryVerified = expectedCommitPresent
            && gitExitCode(["merge-base", "--is-ancestor", currentHead, expectedHead], in: repository) == 0
        if expectedCommitPresent, !ancestryVerified {
            issues.append("target HEAD is not an ancestor of the expected remote HEAD")
        }

        return ProjectFastForwardPreflight(
            repositoryPath: repository.path,
            credentialsAvailable: credentialsAvailable,
            branchAvailable: branchAvailable,
            remoteHead: remoteHead,
            identityMatches: identityMatches,
            branchMatches: branchMatches,
            currentHeadMatches: currentHeadMatches,
            workingTreeClean: workingTreeClean,
            stashEmpty: stashEmpty,
            expectedCommitPresent: expectedCommitPresent,
            ancestryVerified: ancestryVerified,
            issues: issues
        )
    }

    public func apply(
        repositoryPath: String,
        expectedIdentity: String,
        remoteURL: String,
        branch: String,
        currentHead: String,
        expectedHead: String,
        device: String,
        baseURL: URL,
        confirmed: Bool
    ) throws -> ProjectRepositorySnapshot {
        guard confirmed else { throw ProjectSyncError.confirmationRequired }
        let initial = try preflight(
            repositoryPath: repositoryPath,
            expectedIdentity: expectedIdentity,
            remoteURL: remoteURL,
            branch: branch,
            currentHead: currentHead,
            expectedHead: expectedHead,
            device: device,
            baseURL: baseURL
        )
        guard initial.ready else { throw ProjectSyncError.preflightFailed(initial.issues) }

        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "-C", initial.repositoryPath,
                "fetch", "--no-tags", "--", remoteURL, "refs/heads/\(branch)",
            ]
        )
        let fetchedHead = gitText(["rev-parse", "FETCH_HEAD"], in: URL(fileURLWithPath: initial.repositoryPath))
        guard fetchedHead == expectedHead else {
            throw ProjectSyncError.fastForwardVerificationFailed(
                "fetched HEAD is \(fetchedHead ?? "missing"), expected \(expectedHead)"
            )
        }

        let afterFetch = try preflight(
            repositoryPath: initial.repositoryPath,
            expectedIdentity: expectedIdentity,
            remoteURL: remoteURL,
            branch: branch,
            currentHead: currentHead,
            expectedHead: expectedHead,
            device: device,
            baseURL: baseURL
        )
        guard afterFetch.ready, afterFetch.expectedCommitPresent, afterFetch.ancestryVerified else {
            let issues = afterFetch.issues + (afterFetch.ancestryVerified
                ? []
                : ["fast-forward ancestry could not be verified after fetch"])
            throw ProjectSyncError.preflightFailed(issues)
        }

        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: ["-C", initial.repositoryPath, "checkout", "-B", branch, expectedHead]
        )
        let snapshot = try GitRepositoryInspector(
            processRunner: processRunner,
            gitExecutable: gitExecutable
        ).inspect(
            repositoryRoot: URL(fileURLWithPath: initial.repositoryPath),
            device: device
        )
        guard snapshot.identity == expectedIdentity else {
            throw ProjectSyncError.fastForwardVerificationFailed(
                "expected identity \(expectedIdentity), found \(snapshot.identity)"
            )
        }
        guard snapshot.branch == branch, snapshot.head == expectedHead else {
            throw ProjectSyncError.fastForwardVerificationFailed(
                "expected \(branch) @ \(expectedHead), found "
                    + "\(snapshot.branch ?? "detached") @ \(snapshot.head ?? "no HEAD")"
            )
        }
        guard snapshot.workingTree.isClean else {
            throw ProjectSyncError.fastForwardVerificationFailed("working tree is not clean after checkout")
        }
        return snapshot
    }

    private func expandedAbsoluteURL(path: String, baseURL: URL) throws -> URL {
        guard path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else {
            throw ProjectSyncError.invalidRepositoryPath(path)
        }
        return URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
    }

    private func gitExitCode(_ arguments: [String], in repository: URL) -> Int32 {
        (try? processRunner.run(
            executable: gitExecutable,
            arguments: ["--no-optional-locks", "-C", repository.path] + arguments,
            check: false
        ).exitCode) ?? -1
    }

    private func gitText(_ arguments: [String], in repository: URL) -> String? {
        guard let result = try? processRunner.run(
            executable: gitExecutable,
            arguments: ["--no-optional-locks", "-C", repository.path] + arguments,
            check: false
        ), result.exitCode == 0 else { return nil }
        let value = String(data: result.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private func firstField(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
    }
}

public struct ProjectSyncExecutor {
    private let cloneService: ProjectCloneService
    private let fastForwardService: ProjectFastForwardService
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        cloneService: ProjectCloneService = ProjectCloneService(),
        fastForwardService: ProjectFastForwardService = ProjectFastForwardService(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.cloneService = cloneService
        self.fastForwardService = fastForwardService
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func prepare(
        _ plan: ProjectSyncPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> ProjectSyncPlan {
        guard plan.action == .clone || plan.action == .fastForward else { return plan }
        guard let target = configuration.devices.first(where: { $0.name == plan.targetDevice }) else {
            throw ProjectSyncError.deviceNotFound(plan.targetDevice)
        }
        guard
            let remoteURL = plan.remoteURL,
            let destinationPath = plan.destinationPath,
            let branch = plan.branch,
            let expectedHead = plan.expectedHead
        else { return blocked(plan, reason: "sync plan is missing required repository metadata") }

        var prepared = plan
        switch plan.action {
        case .clone:
            let preflight: ProjectClonePreflight
            switch target.kind {
            case .local:
                preflight = try cloneService.preflight(
                    remoteURL: remoteURL,
                    destinationPath: destinationPath,
                    branch: branch,
                    expectedHead: expectedHead,
                    baseURL: baseURL
                )
            case .ssh:
                preflight = try remoteClonePreflight(
                    target: target,
                    remoteURL: remoteURL,
                    destinationPath: destinationPath,
                    branch: branch,
                    expectedHead: expectedHead
                )
            }
            prepared.preflight = preflight
            if !preflight.ready {
                prepared.action = .blocked
                prepared.blockers.append(contentsOf: preflight.issues)
            }
        case .fastForward:
            guard let currentHead = plan.targetCurrentHead else {
                return blocked(plan, reason: "fast-forward plan is missing the target HEAD")
            }
            let preflight: ProjectFastForwardPreflight
            switch target.kind {
            case .local:
                preflight = try fastForwardService.preflight(
                    repositoryPath: destinationPath,
                    expectedIdentity: plan.project,
                    remoteURL: remoteURL,
                    branch: branch,
                    currentHead: currentHead,
                    expectedHead: expectedHead,
                    device: target.name,
                    baseURL: baseURL
                )
            case .ssh:
                preflight = try remoteFastForwardPreflight(
                    target: target,
                    project: plan.project,
                    repositoryPath: destinationPath,
                    remoteURL: remoteURL,
                    branch: branch,
                    currentHead: currentHead,
                    expectedHead: expectedHead
                )
            }
            prepared.fastForwardPreflight = preflight
            if !preflight.ready {
                prepared.action = .blocked
                prepared.blockers.append(contentsOf: preflight.issues)
            }
        case .blocked, .noChanges:
            break
        }
        return prepared
    }

    public func apply(
        _ plan: ProjectSyncPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> ProjectRepositorySnapshot {
        guard confirmed else { throw ProjectSyncError.confirmationRequired }
        guard plan.readyToApply else { throw ProjectSyncError.planBlocked(plan.blockers) }
        guard let target = configuration.devices.first(where: { $0.name == plan.targetDevice }) else {
            throw ProjectSyncError.deviceNotFound(plan.targetDevice)
        }
        guard
            let remoteURL = plan.remoteURL,
            let destinationPath = plan.destinationPath,
            let branch = plan.branch,
            let expectedHead = plan.expectedHead
        else { throw ProjectSyncError.planBlocked(["sync plan is missing required repository metadata"]) }

        switch plan.action {
        case .clone:
            switch target.kind {
            case .local:
                return try cloneService.apply(
                    remoteURL: remoteURL,
                    destinationPath: destinationPath,
                    branch: branch,
                    expectedHead: expectedHead,
                    device: target.name,
                    baseURL: baseURL,
                    confirmed: true
                )
            case .ssh:
                return try remoteCloneApply(
                    target: target,
                    remoteURL: remoteURL,
                    destinationPath: destinationPath,
                    branch: branch,
                    expectedHead: expectedHead
                )
            }
        case .fastForward:
            guard let currentHead = plan.targetCurrentHead else {
                throw ProjectSyncError.planBlocked(["fast-forward plan is missing the target HEAD"])
            }
            switch target.kind {
            case .local:
                return try fastForwardService.apply(
                    repositoryPath: destinationPath,
                    expectedIdentity: plan.project,
                    remoteURL: remoteURL,
                    branch: branch,
                    currentHead: currentHead,
                    expectedHead: expectedHead,
                    device: target.name,
                    baseURL: baseURL,
                    confirmed: true
                )
            case .ssh:
                return try remoteFastForwardApply(
                    target: target,
                    project: plan.project,
                    repositoryPath: destinationPath,
                    remoteURL: remoteURL,
                    branch: branch,
                    currentHead: currentHead,
                    expectedHead: expectedHead
                )
            }
        case .blocked, .noChanges:
            throw ProjectSyncError.planBlocked(plan.blockers)
        }
    }

    private func remoteClonePreflight(
        target: DeviceConfiguration,
        remoteURL: String,
        destinationPath: String,
        branch: String,
        expectedHead: String
    ) throws -> ProjectClonePreflight {
        let data = try runRemote(
            target: target,
            operation: "clone-preflight",
            remoteURL: remoteURL,
            destinationPath: destinationPath,
            branch: branch,
            expectedHead: expectedHead,
            confirm: false
        )
        guard let result = try? Serialization.decoder().decode(ProjectClonePreflight.self, from: data) else {
            throw ProjectSyncError.invalidRemoteOutput(target.name)
        }
        return result
    }

    private func remoteCloneApply(
        target: DeviceConfiguration,
        remoteURL: String,
        destinationPath: String,
        branch: String,
        expectedHead: String
    ) throws -> ProjectRepositorySnapshot {
        let data = try runRemote(
            target: target,
            operation: "clone-apply",
            remoteURL: remoteURL,
            destinationPath: destinationPath,
            branch: branch,
            expectedHead: expectedHead,
            confirm: true
        )
        guard var result = try? Serialization.decoder().decode(ProjectRepositorySnapshot.self, from: data) else {
            throw ProjectSyncError.invalidRemoteOutput(target.name)
        }
        result.device = target.name
        return result
    }

    private func remoteFastForwardPreflight(
        target: DeviceConfiguration,
        project: String,
        repositoryPath: String,
        remoteURL: String,
        branch: String,
        currentHead: String,
        expectedHead: String
    ) throws -> ProjectFastForwardPreflight {
        let data = try runRemoteFastForward(
            target: target,
            operation: "fast-forward-preflight",
            project: project,
            repositoryPath: repositoryPath,
            remoteURL: remoteURL,
            branch: branch,
            currentHead: currentHead,
            expectedHead: expectedHead,
            confirm: false
        )
        guard let result = try? Serialization.decoder().decode(
            ProjectFastForwardPreflight.self,
            from: data
        ) else {
            throw ProjectSyncError.invalidRemoteOutput(target.name)
        }
        return result
    }

    private func remoteFastForwardApply(
        target: DeviceConfiguration,
        project: String,
        repositoryPath: String,
        remoteURL: String,
        branch: String,
        currentHead: String,
        expectedHead: String
    ) throws -> ProjectRepositorySnapshot {
        let data = try runRemoteFastForward(
            target: target,
            operation: "fast-forward-apply",
            project: project,
            repositoryPath: repositoryPath,
            remoteURL: remoteURL,
            branch: branch,
            currentHead: currentHead,
            expectedHead: expectedHead,
            confirm: true
        )
        guard var result = try? Serialization.decoder().decode(ProjectRepositorySnapshot.self, from: data) else {
            throw ProjectSyncError.invalidRemoteOutput(target.name)
        }
        result.device = target.name
        return result
    }

    private func runRemote(
        target: DeviceConfiguration,
        operation: String,
        remoteURL: String,
        destinationPath: String,
        branch: String,
        expectedHead: String,
        confirm: Bool
    ) throws -> Data {
        guard let host = target.host else { throw ConfigurationError.missingSSHHost(target.name) }
        var parts = [
            target.executable, "projects", operation,
            "--json", "--device", target.name,
            "--remote", remoteURL,
            "--destination", destinationPath,
            "--branch", branch,
            "--expected-head", expectedHead,
        ]
        if confirm { parts.append("--confirm") }
        let command = parts.map(ShellEscaping.quote).joined(separator: " ")
        return try processRunner.run(
            executable: sshExecutable,
            arguments: ["-o", "BatchMode=yes", host, command]
        ).stdout
    }

    private func runRemoteFastForward(
        target: DeviceConfiguration,
        operation: String,
        project: String,
        repositoryPath: String,
        remoteURL: String,
        branch: String,
        currentHead: String,
        expectedHead: String,
        confirm: Bool
    ) throws -> Data {
        guard let host = target.host else { throw ConfigurationError.missingSSHHost(target.name) }
        var parts = [
            target.executable, "projects", operation,
            "--json", "--device", target.name,
            "--project", project,
            "--repository", repositoryPath,
            "--remote", remoteURL,
            "--branch", branch,
            "--current-head", currentHead,
            "--expected-head", expectedHead,
        ]
        if confirm { parts.append("--confirm") }
        let command = parts.map(ShellEscaping.quote).joined(separator: " ")
        return try processRunner.run(
            executable: sshExecutable,
            arguments: ["-o", "BatchMode=yes", host, command]
        ).stdout
    }

    private func blocked(_ plan: ProjectSyncPlan, reason: String) -> ProjectSyncPlan {
        var plan = plan
        plan.action = .blocked
        plan.blockers.append(reason)
        return plan
    }
}
