import Foundation

public enum ResumeReadinessState: String, Codable, Sendable {
    case blocked
    case missingProject
    case ready
}

public struct ProjectCommitAvailability: Codable, Equatable, Sendable {
    public var device: String
    public var repositoryPath: String
    public var commit: String
    public var available: Bool
    public var issue: String?

    public init(
        device: String,
        repositoryPath: String,
        commit: String,
        available: Bool,
        issue: String? = nil
    ) {
        self.device = device
        self.repositoryPath = repositoryPath
        self.commit = commit
        self.available = available
        self.issue = issue
    }
}

public struct ResumeOwningHostAlternative: Codable, Equatable, Sendable {
    public var device: String
    public var host: String?
    public var command: String

    public init(device: String, host: String?, command: String) {
        self.device = device
        self.host = host
        self.command = command
    }
}

public struct ResumeReadinessReport: Codable, Equatable, Sendable {
    public var state: ResumeReadinessState
    public var threadID: String
    public var owningDevice: String
    public var targetDevice: String
    public var resolvedWorkingDirectory: String
    public var projectIdentity: String?
    public var repository: ProjectRepositorySnapshot?
    public var requiredCommit: String?
    public var commitAvailability: ProjectCommitAvailability?
    public var issues: [String]
    public var warnings: [String]
    public var owningHostAlternative: ResumeOwningHostAlternative

    public init(
        state: ResumeReadinessState,
        threadID: String,
        owningDevice: String,
        targetDevice: String,
        resolvedWorkingDirectory: String,
        projectIdentity: String? = nil,
        repository: ProjectRepositorySnapshot? = nil,
        requiredCommit: String? = nil,
        commitAvailability: ProjectCommitAvailability? = nil,
        issues: [String] = [],
        warnings: [String] = [],
        owningHostAlternative: ResumeOwningHostAlternative
    ) {
        self.state = state
        self.threadID = threadID
        self.owningDevice = owningDevice
        self.targetDevice = targetDevice
        self.resolvedWorkingDirectory = resolvedWorkingDirectory
        self.projectIdentity = projectIdentity
        self.repository = repository
        self.requiredCommit = requiredCommit
        self.commitAvailability = commitAvailability
        self.issues = issues
        self.warnings = warnings
        self.owningHostAlternative = owningHostAlternative
    }

    public var ready: Bool { state == .ready && issues.isEmpty }
}

public struct CloneAndResumePlan: Codable, Equatable, Sendable {
    public var readiness: ResumeReadinessReport
    public var projectSync: ProjectSyncPlan

    public init(readiness: ResumeReadinessReport, projectSync: ProjectSyncPlan) {
        self.readiness = readiness
        self.projectSync = projectSync
    }
}

public struct ProjectCommitAvailabilityService {
    private let processRunner: ProcessRunner
    private let gitExecutable: String
    private let sshExecutable: String

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        gitExecutable: String = "/usr/bin/git",
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.processRunner = processRunner
        self.gitExecutable = gitExecutable
        self.sshExecutable = sshExecutable
    }

    public func check(
        device: DeviceConfiguration,
        repositoryPath: String,
        commit: String,
        baseURL: URL
    ) -> ProjectCommitAvailability {
        switch device.kind {
        case .local:
            return checkLocal(
                device: device.name,
                repositoryPath: repositoryPath,
                commit: commit,
                baseURL: baseURL
            )
        case .ssh:
            return checkRemote(device: device, repositoryPath: repositoryPath, commit: commit)
        }
    }

    public func checkLocal(
        device: String,
        repositoryPath: String,
        commit: String,
        baseURL: URL
    ) -> ProjectCommitAvailability {
        guard repositoryPath.hasPrefix("/") || repositoryPath == "~" || repositoryPath.hasPrefix("~/") else {
            return ProjectCommitAvailability(
                device: device,
                repositoryPath: repositoryPath,
                commit: commit,
                available: false,
                issue: "repository path is not absolute"
            )
        }
        let repository = URL.expandedFileURL(path: repositoryPath, relativeTo: baseURL).standardizedFileURL
        do {
            let result = try processRunner.run(
                executable: gitExecutable,
                arguments: [
                    "--no-optional-locks", "-C", repository.path,
                    "cat-file", "-e", "\(commit)^{commit}",
                ],
                check: false
            )
            return ProjectCommitAvailability(
                device: device,
                repositoryPath: repository.path,
                commit: commit,
                available: result.exitCode == 0,
                issue: result.exitCode == 0 ? nil : "required commit is unavailable in the repository"
            )
        } catch {
            return ProjectCommitAvailability(
                device: device,
                repositoryPath: repository.path,
                commit: commit,
                available: false,
                issue: String(describing: error)
            )
        }
    }

    private func checkRemote(
        device: DeviceConfiguration,
        repositoryPath: String,
        commit: String
    ) -> ProjectCommitAvailability {
        guard let host = device.host else {
            return ProjectCommitAvailability(
                device: device.name,
                repositoryPath: repositoryPath,
                commit: commit,
                available: false,
                issue: ConfigurationError.missingSSHHost(device.name).description
            )
        }
        let parts = [
            device.executable, "projects", "commit-check", "--json",
            "--device", device.name,
            "--repository", repositoryPath,
            "--commit", commit,
        ]
        let command = parts.map(ShellEscaping.quote).joined(separator: " ")
        do {
            let output = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command]
            ).stdout
            guard var result = try? Serialization.decoder().decode(
                ProjectCommitAvailability.self,
                from: output
            ) else {
                throw ProjectSyncError.invalidRemoteOutput(device.name)
            }
            result.device = device.name
            return result
        } catch {
            return ProjectCommitAvailability(
                device: device.name,
                repositoryPath: repositoryPath,
                commit: commit,
                available: false,
                issue: String(describing: error)
            )
        }
    }
}

public struct ResumeReadinessService {
    private let commitService: ProjectCommitAvailabilityService

    public init(commitService: ProjectCommitAvailabilityService = ProjectCommitAvailabilityService()) {
        self.commitService = commitService
    }

    public func evaluate(
        threadID: String,
        targetDevice requestedTarget: String? = nil,
        index: ThreadIndex,
        configuration: SyncCodexConfiguration,
        projectPathMappings: [ProjectPathMapping],
        projectStatus: ProjectStatusReport,
        baseURL: URL
    ) throws -> ResumeReadinessReport {
        let matches = index.threads.filter { $0.id == threadID }
        guard let thread = matches.first else { throw ResumeError.threadNotFound(threadID) }
        guard matches.count == 1 else { throw ResumeError.duplicateThread(threadID) }
        guard let owner = configuration.devices.first(where: { $0.name == thread.device }) else {
            throw ResumeError.deviceNotFound(thread.device)
        }
        let targetName = requestedTarget ?? owner.name
        guard let target = configuration.devices.first(where: { $0.name == targetName }) else {
            throw ResumeError.deviceNotFound(targetName)
        }
        let resolvedPath = try ProjectPathMappingStore.resolve(
            path: thread.cwd,
            device: target.name,
            mappings: projectPathMappings
        )
        let alternative = ResumeOwningHostAlternative(
            device: owner.name,
            host: owner.host,
            command: "sync-codex resume \(thread.id)"
        )
        let identity = thread.gitRepositoryURL.flatMap(ProjectIdentity.normalizedRemoteURL)

        guard target.name == owner.name else {
            return ResumeReadinessReport(
                state: .blocked,
                threadID: thread.id,
                owningDevice: owner.name,
                targetDevice: target.name,
                resolvedWorkingDirectory: resolvedPath,
                projectIdentity: identity,
                requiredCommit: thread.gitCommit,
                issues: [
                    "thread session is owned by \(owner.name); direct resume on \(target.name) is unavailable",
                ],
                owningHostAlternative: alternative
            )
        }

        let hasGitRequirement = thread.gitCommit != nil
            || thread.gitBranch != nil
            || thread.gitRepositoryURL != nil
        guard hasGitRequirement else {
            return ResumeReadinessReport(
                state: .ready,
                threadID: thread.id,
                owningDevice: owner.name,
                targetDevice: target.name,
                resolvedWorkingDirectory: resolvedPath,
                warnings: ["thread has no Git metadata; only the working directory can be validated"],
                owningHostAlternative: alternative
            )
        }

        let deviceStatus = projectStatus.devices.first(where: { $0.device == target.name })
        var issues = deviceStatus?.issues.map { "project scan issue: \($0.message)" } ?? []
        let repositories = deviceStatus?.repositories ?? []
        let pathRepository = repositories
            .filter { isSamePathOrDescendant(resolvedPath, of: $0.path) }
            .max { $0.path.count < $1.path.count }
        let identityRepositories = identity.map { expected in
            repositories.filter { $0.identity == expected }
        } ?? []

        if let identity, let pathRepository, pathRepository.identity != identity {
            issues.append(
                "project identity mismatch at \(resolvedPath): expected \(identity), found \(pathRepository.identity)"
            )
            if identityRepositories.isEmpty {
                return report(
                    state: .blocked,
                    thread: thread,
                    target: target,
                    resolvedPath: resolvedPath,
                    identity: identity,
                    repository: pathRepository,
                    issues: issues,
                    alternative: alternative
                )
            }
        }
        let repository = identity == nil
            ? pathRepository
            : identityRepositories.first(where: { isSamePathOrDescendant(resolvedPath, of: $0.path) })

        guard let repository else {
            if let foundElsewhere = identityRepositories.first {
                issues.append(
                    "project exists at \(foundElsewhere.path), but thread cwd resolves to \(resolvedPath); "
                        + "add a project path mapping before resume"
                )
                return report(
                    state: .blocked,
                    thread: thread,
                    target: target,
                    resolvedPath: resolvedPath,
                    identity: identity,
                    repository: foundElsewhere,
                    issues: issues,
                    alternative: alternative
                )
            }
            issues.append("required project is missing on \(target.name)")
            return report(
                state: .missingProject,
                thread: thread,
                target: target,
                resolvedPath: resolvedPath,
                identity: identity,
                issues: issues,
                alternative: alternative
            )
        }

        if !repository.workingTree.isClean {
            issues.append("project working tree is dirty at \(repository.path)")
        }
        if repository.workingTree.stashes > 0 {
            issues.append("project stash is not empty at \(repository.path)")
        }
        if let requiredBranch = thread.gitBranch, repository.branch != requiredBranch {
            issues.append(
                "project branch mismatch: thread requires \(requiredBranch), "
                    + "repository is \(repository.branch ?? "detached HEAD")"
            )
        }
        guard let requiredCommit = thread.gitCommit else {
            issues.append("thread Git metadata does not contain a required commit hash")
            return report(
                state: .blocked,
                thread: thread,
                target: target,
                resolvedPath: resolvedPath,
                identity: identity,
                repository: repository,
                issues: issues,
                alternative: alternative
            )
        }
        let availability = commitService.check(
            device: target,
            repositoryPath: repository.path,
            commit: requiredCommit,
            baseURL: baseURL
        )
        if !availability.available {
            issues.append(availability.issue ?? "required commit is unavailable")
        }
        var warnings: [String] = []
        if repository.head != requiredCommit {
            warnings.append(
                "repository HEAD differs from the thread's recorded commit, but the required commit is available"
            )
        }
        return ResumeReadinessReport(
            state: issues.isEmpty ? .ready : .blocked,
            threadID: thread.id,
            owningDevice: owner.name,
            targetDevice: target.name,
            resolvedWorkingDirectory: resolvedPath,
            projectIdentity: identity,
            repository: repository,
            requiredCommit: requiredCommit,
            commitAvailability: availability,
            issues: issues,
            warnings: warnings,
            owningHostAlternative: alternative
        )
    }

    private func report(
        state: ResumeReadinessState,
        thread: ThreadRecord,
        target: DeviceConfiguration,
        resolvedPath: String,
        identity: String?,
        repository: ProjectRepositorySnapshot? = nil,
        issues: [String],
        alternative: ResumeOwningHostAlternative
    ) -> ResumeReadinessReport {
        ResumeReadinessReport(
            state: state,
            threadID: thread.id,
            owningDevice: thread.device,
            targetDevice: target.name,
            resolvedWorkingDirectory: resolvedPath,
            projectIdentity: identity,
            repository: repository,
            requiredCommit: thread.gitCommit,
            issues: issues,
            owningHostAlternative: alternative
        )
    }

    private func isSamePathOrDescendant(_ path: String, of root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
}
