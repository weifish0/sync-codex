import CryptoKit
import Foundation

public struct ProjectHandoffExecutor {
    private let bundleService: GitBundleHandoffService
    private let rolloutService: ThreadRolloutTransferService
    private let forkService: CodexThreadForkService
    private let recordStore: ProjectHandoffRecordStore
    private let processRunner: ProcessRunner
    private let sshExecutable: String
    private let verifyPersistedSession: Bool

    public init(
        bundleService: GitBundleHandoffService = GitBundleHandoffService(),
        rolloutService: ThreadRolloutTransferService = ThreadRolloutTransferService(),
        forkService: CodexThreadForkService = CodexThreadForkService(),
        recordStore: ProjectHandoffRecordStore = ProjectHandoffRecordStore(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh",
        verifyPersistedSession: Bool = true
    ) {
        self.bundleService = bundleService
        self.rolloutService = rolloutService
        self.forkService = forkService
        self.recordStore = recordStore
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
        self.verifyPersistedSession = verifyPersistedSession
    }

    public func apply(
        _ plan: ProjectHandoffPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> ProjectHandoffRecord {
        guard confirmed else { throw ProjectHandoffError.confirmationRequired }
        guard plan.readyToApply else { throw ProjectHandoffError.planBlocked(plan.blockers) }
        guard let source = configuration.devices.first(where: { $0.name == plan.sourceDevice }) else {
            throw ResumeError.deviceNotFound(plan.sourceDevice)
        }
        guard let target = configuration.devices.first(where: { $0.name == plan.targetDevice }) else {
            throw ResumeError.deviceNotFound(plan.targetDevice)
        }

        let artifact = try createBundle(plan: plan, source: source, baseURL: baseURL)
        var record = ProjectHandoffRecord(
            handoffID: plan.handoffID,
            status: .started,
            sourceThreadID: plan.sourceThreadID,
            sourceDevice: plan.sourceDevice,
            targetDevice: plan.targetDevice,
            projectIdentity: plan.projectIdentity,
            sourceBranch: plan.sourceBranch,
            sourceHead: plan.sourceHead,
            sourceUpstreamHead: plan.sourceUpstreamHead,
            targetOriginalHead: plan.targetOriginalHead,
            targetRepositoryPath: plan.targetRepositoryPath,
            handoffRef: plan.handoffRef,
            handoffBranch: plan.handoffBranch,
            bundleSHA256: artifact.manifest.bundleSHA256,
            bundleBytes: artifact.manifest.bundleBytes
        )
        try recordStore.save(record, configuration: configuration, baseURL: baseURL)

        do {
            _ = try applyBundle(
                artifact,
                plan: plan,
                target: target,
                baseURL: baseURL
            )
            record.status = .projectApplied
            try recordStore.save(record, configuration: configuration, baseURL: baseURL)
            let rollout = try rolloutService.export(
                sourceFile: plan.sourceRolloutPath,
                from: source,
                baseURL: baseURL
            )
            guard !rollout.isEmpty else {
                throw ProjectHandoffError.threadForkFailed("source rollout is empty")
            }
            let fork = try forkService.fork(
                rolloutData: rollout,
                sourceThreadID: plan.sourceThreadID,
                targetDevice: target,
                workingDirectory: plan.targetWorkingDirectory,
                baseURL: baseURL,
                verifyPersistedSession: verifyPersistedSession
            )
            record.status = .forked
            record.destinationThreadID = fork.destinationThreadID
            record.forkedFromThreadID = fork.forkedFromThreadID
            record.completedAt = Date()
            try recordStore.save(record, configuration: configuration, baseURL: baseURL)
            return record
        } catch {
            record.status = .failed
            record.error = String(describing: error)
            record.completedAt = Date()
            try? recordStore.save(record, configuration: configuration, baseURL: baseURL)
            throw error
        }
    }

    private func createBundle(
        plan: ProjectHandoffPlan,
        source: DeviceConfiguration,
        baseURL: URL
    ) throws -> GitBundleArtifact {
        switch source.kind {
        case .local:
            return try bundleService.create(
                repositoryPath: plan.sourceRepositoryPath,
                branch: plan.sourceBranch,
                upstream: plan.sourceUpstream,
                expectedHead: plan.sourceHead,
                prerequisiteHead: plan.sourceUpstreamHead,
                requiredCommit: plan.threadRequiredCommit,
                baseURL: baseURL
            )
        case .ssh:
            guard let host = source.host else { throw ConfigurationError.missingSSHHost(source.name) }
            let command = [
                source.executable,
                "handoff", "bundle-create",
                "--repository", plan.sourceRepositoryPath,
                "--branch", plan.sourceBranch,
                "--upstream", plan.sourceUpstream,
                "--expected-head", plan.sourceHead,
                "--prerequisite-head", plan.sourceUpstreamHead,
                "--required-commit", plan.threadRequiredCommit,
            ].map(ShellEscaping.quote).joined(separator: " ")
            let data = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command]
            ).stdout
            guard !data.isEmpty else {
                throw ProjectHandoffError.invalidRemoteOutput(source.name)
            }
            return GitBundleArtifact(
                data: data,
                manifest: GitBundleManifest(
                    sourceBranch: plan.sourceBranch,
                    sourceHead: plan.sourceHead,
                    prerequisiteHead: plan.sourceUpstreamHead,
                    bundleSHA256: sha256(data),
                    bundleBytes: data.count
                )
            )
        }
    }

    private func applyBundle(
        _ artifact: GitBundleArtifact,
        plan: ProjectHandoffPlan,
        target: DeviceConfiguration,
        baseURL: URL
    ) throws -> GitBundleApplyResult {
        switch target.kind {
        case .local:
            return try bundleService.apply(
                bundleData: artifact.data,
                repositoryPath: plan.targetRepositoryPath,
                device: target.name,
                expectedIdentity: plan.projectIdentity,
                sourceBranch: plan.sourceBranch,
                expectedSourceHead: plan.sourceHead,
                prerequisiteHead: plan.sourceUpstreamHead,
                targetOriginalHead: plan.targetOriginalHead,
                requiredCommit: plan.threadRequiredCommit,
                handoffRef: plan.handoffRef,
                handoffBranch: plan.handoffBranch,
                expectedSHA256: artifact.manifest.bundleSHA256,
                baseURL: baseURL,
                confirmed: true
            )
        case .ssh:
            guard let host = target.host else { throw ConfigurationError.missingSSHHost(target.name) }
            let command = [
                target.executable,
                "handoff", "bundle-apply",
                "--repository", plan.targetRepositoryPath,
                "--device", target.name,
                "--project", plan.projectIdentity,
                "--source-branch", plan.sourceBranch,
                "--source-head", plan.sourceHead,
                "--prerequisite-head", plan.sourceUpstreamHead,
                "--target-head", plan.targetOriginalHead,
                "--required-commit", plan.threadRequiredCommit,
                "--handoff-ref", plan.handoffRef,
                "--handoff-branch", plan.handoffBranch,
                "--sha256", artifact.manifest.bundleSHA256,
                "--confirm", "--json",
            ].map(ShellEscaping.quote).joined(separator: " ")
            let output = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, command],
                input: artifact.data
            ).stdout
            guard let result = try? Serialization.decoder().decode(
                GitBundleApplyResult.self,
                from: output
            ) else {
                throw ProjectHandoffError.invalidRemoteOutput(target.name)
            }
            guard result.repository.device == target.name,
                  result.repository.identity == plan.projectIdentity,
                  result.repository.head == plan.sourceHead,
                  result.repository.branch == plan.handoffBranch,
                  result.requiredCommitAvailable else {
                throw ProjectHandoffError.bundleVerificationFailed("remote target verification result is inconsistent")
            }
            return result
        }
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
