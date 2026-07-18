import CryptoKit
import Foundation

public struct GitBundleManifest: Codable, Equatable, Sendable {
    public var sourceBranch: String
    public var sourceHead: String
    public var prerequisiteHead: String
    public var bundleSHA256: String
    public var bundleBytes: Int

    public init(
        sourceBranch: String,
        sourceHead: String,
        prerequisiteHead: String,
        bundleSHA256: String,
        bundleBytes: Int
    ) {
        self.sourceBranch = sourceBranch
        self.sourceHead = sourceHead
        self.prerequisiteHead = prerequisiteHead
        self.bundleSHA256 = bundleSHA256
        self.bundleBytes = bundleBytes
    }
}

public struct GitBundleArtifact: Sendable {
    public var data: Data
    public var manifest: GitBundleManifest

    public init(data: Data, manifest: GitBundleManifest) {
        self.data = data
        self.manifest = manifest
    }
}

public struct GitBundleApplyResult: Codable, Equatable, Sendable {
    public var manifest: GitBundleManifest
    public var repository: ProjectRepositorySnapshot
    public var handoffRef: String
    public var handoffBranch: String
    public var requiredCommitAvailable: Bool

    public init(
        manifest: GitBundleManifest,
        repository: ProjectRepositorySnapshot,
        handoffRef: String,
        handoffBranch: String,
        requiredCommitAvailable: Bool
    ) {
        self.manifest = manifest
        self.repository = repository
        self.handoffRef = handoffRef
        self.handoffBranch = handoffBranch
        self.requiredCommitAvailable = requiredCommitAvailable
    }
}

public struct GitBundleHandoffService {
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

    public func create(
        repositoryPath: String,
        branch: String,
        upstream: String,
        expectedHead: String,
        prerequisiteHead: String,
        requiredCommit: String,
        baseURL: URL
    ) throws -> GitBundleArtifact {
        let repository = try expandedRepository(path: repositoryPath, baseURL: baseURL)
        guard gitText(["rev-parse", "HEAD"], in: repository) == expectedHead else {
            throw ProjectHandoffError.bundleCreationFailed("source HEAD changed after planning")
        }
        guard gitText(["rev-parse", upstream], in: repository) == prerequisiteHead else {
            throw ProjectHandoffError.bundleCreationFailed("source upstream changed after planning")
        }
        guard gitExitCode(["merge-base", "--is-ancestor", prerequisiteHead, expectedHead], in: repository) == 0 else {
            throw ProjectHandoffError.bundleCreationFailed("source HEAD is not a descendant of its upstream")
        }
        guard gitExitCode(["merge-base", "--is-ancestor", requiredCommit, expectedHead], in: repository) == 0 else {
            throw ProjectHandoffError.bundleCreationFailed("thread commit is not an ancestor of source HEAD")
        }
        guard let count = gitText(["rev-list", "--count", "\(upstream)..HEAD"], in: repository)
            .flatMap(Int.init), count > 0 else {
            throw ProjectHandoffError.bundleCreationFailed("source has no unpushed commits")
        }

        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try SecureFileSystem.createPrivateDirectory(at: temporary)
        defer { try? fileManager.removeItem(at: temporary) }
        let bundle = temporary.appendingPathComponent("handoff.bundle")
        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "-C", repository.path,
                "bundle", "create", bundle.path,
                "refs/heads/\(branch)", "^\(upstream)",
            ]
        )
        try SecureFileSystem.protectFile(at: bundle)
        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: ["-C", repository.path, "bundle", "verify", bundle.path]
        )
        guard let advertised = bundleHead(bundle: bundle, branch: branch), advertised == expectedHead else {
            throw ProjectHandoffError.bundleCreationFailed(
                "bundle advertises \(bundleHead(bundle: bundle, branch: branch) ?? "no branch"), expected \(expectedHead)"
            )
        }
        let data = try Data(contentsOf: bundle)
        return GitBundleArtifact(
            data: data,
            manifest: GitBundleManifest(
                sourceBranch: branch,
                sourceHead: expectedHead,
                prerequisiteHead: prerequisiteHead,
                bundleSHA256: sha256(data),
                bundleBytes: data.count
            )
        )
    }

    public func apply(
        bundleData: Data,
        repositoryPath: String,
        device: String,
        expectedIdentity: String,
        sourceBranch: String,
        expectedSourceHead: String,
        prerequisiteHead: String,
        targetOriginalHead: String,
        requiredCommit: String,
        handoffRef: String,
        handoffBranch: String,
        expectedSHA256: String,
        baseURL: URL,
        confirmed: Bool
    ) throws -> GitBundleApplyResult {
        guard confirmed else { throw ProjectHandoffError.confirmationRequired }
        let repository = try expandedRepository(path: repositoryPath, baseURL: baseURL)
        let before = try GitRepositoryInspector(
            processRunner: processRunner,
            gitExecutable: gitExecutable
        ).inspect(repositoryRoot: repository, device: device)
        var blockers: [String] = []
        if before.identity != expectedIdentity { blockers.append("target project identity changed") }
        if before.head != targetOriginalHead { blockers.append("target HEAD changed after planning") }
        if before.branch != sourceBranch { blockers.append("target branch changed after planning") }
        if !before.workingTree.isClean { blockers.append("target working tree is dirty") }
        if before.workingTree.stashes > 0 { blockers.append("target stash is not empty") }
        if sha256(bundleData) != expectedSHA256 { blockers.append("bundle checksum mismatch") }
        guard blockers.isEmpty else { throw ProjectHandoffError.planBlocked(blockers) }

        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try SecureFileSystem.createPrivateDirectory(at: temporary)
        defer { try? fileManager.removeItem(at: temporary) }
        let bundle = temporary.appendingPathComponent("incoming.bundle")
        try SecureFileSystem.writePrivate(bundleData, to: bundle)

        let verify = try processRunner.run(
            executable: gitExecutable,
            arguments: ["-C", repository.path, "bundle", "verify", bundle.path],
            check: false
        )
        guard verify.exitCode == 0 else {
            let message = String(data: verify.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown verification error"
            throw ProjectHandoffError.bundleVerificationFailed(message)
        }
        guard bundleHead(bundle: bundle, branch: sourceBranch) == expectedSourceHead else {
            throw ProjectHandoffError.bundleVerificationFailed("bundle source branch HEAD is unexpected")
        }
        guard gitText(["rev-parse", prerequisiteHead], in: repository) == prerequisiteHead else {
            throw ProjectHandoffError.bundleVerificationFailed("target is missing the bundle prerequisite")
        }
        guard gitExitCode(["show-ref", "--verify", "--quiet", handoffRef], in: repository) != 0 else {
            throw ProjectHandoffError.bundleVerificationFailed("handoff ref already exists: \(handoffRef)")
        }
        let branchRef = "refs/heads/\(handoffBranch)"
        guard gitExitCode(["show-ref", "--verify", "--quiet", branchRef], in: repository) != 0 else {
            throw ProjectHandoffError.bundleVerificationFailed("handoff branch already exists: \(handoffBranch)")
        }

        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: [
                "-C", repository.path,
                "fetch", "--no-tags", "--", bundle.path,
                "refs/heads/\(sourceBranch):\(handoffRef)",
            ]
        )
        guard gitText(["rev-parse", handoffRef], in: repository) == expectedSourceHead else {
            throw ProjectHandoffError.bundleVerificationFailed("fetched handoff ref has the wrong HEAD")
        }
        _ = try processRunner.run(
            executable: gitExecutable,
            arguments: ["-C", repository.path, "checkout", "-b", handoffBranch, handoffRef]
        )
        let after = try GitRepositoryInspector(
            processRunner: processRunner,
            gitExecutable: gitExecutable
        ).inspect(repositoryRoot: repository, device: device)
        let requiredCommitAvailable = gitExitCode(
            ["cat-file", "-e", "\(requiredCommit)^{commit}"],
            in: repository
        ) == 0
        guard
            after.identity == expectedIdentity,
            after.branch == handoffBranch,
            after.head == expectedSourceHead,
            after.workingTree.isClean,
            requiredCommitAvailable
        else {
            throw ProjectHandoffError.bundleVerificationFailed(
                "post-fetch repository identity, branch, HEAD, clean state, or thread commit verification failed"
            )
        }
        return GitBundleApplyResult(
            manifest: GitBundleManifest(
                sourceBranch: sourceBranch,
                sourceHead: expectedSourceHead,
                prerequisiteHead: prerequisiteHead,
                bundleSHA256: expectedSHA256,
                bundleBytes: bundleData.count
            ),
            repository: after,
            handoffRef: handoffRef,
            handoffBranch: handoffBranch,
            requiredCommitAvailable: requiredCommitAvailable
        )
    }

    private func expandedRepository(path: String, baseURL: URL) throws -> URL {
        guard path.hasPrefix("/") || path == "~" || path.hasPrefix("~/") else {
            throw ProjectSyncError.invalidRepositoryPath(path)
        }
        return URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
    }

    private func bundleHead(bundle: URL, branch: String) -> String? {
        guard let result = try? processRunner.run(
            executable: gitExecutable,
            arguments: ["bundle", "list-heads", bundle.path, "refs/heads/\(branch)"],
            check: false
        ), result.exitCode == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)?
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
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

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
