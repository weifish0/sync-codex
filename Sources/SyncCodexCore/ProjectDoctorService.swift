import Foundation

public struct GitWorkingTreeState: Codable, Equatable, Sendable {
    public var staged: Int
    public var modified: Int
    public var untracked: Int
    public var conflicted: Int
    public var stashes: Int

    public init(
        staged: Int = 0,
        modified: Int = 0,
        untracked: Int = 0,
        conflicted: Int = 0,
        stashes: Int = 0
    ) {
        self.staged = staged
        self.modified = modified
        self.untracked = untracked
        self.conflicted = conflicted
        self.stashes = stashes
    }

    public var isClean: Bool {
        staged == 0 && modified == 0 && untracked == 0 && conflicted == 0
    }
}

public struct ProjectRepositorySnapshot: Codable, Equatable, Sendable, Identifiable {
    public var device: String
    public var identity: String
    public var path: String
    public var remoteName: String?
    public var remoteURL: String?
    public var branch: String?
    public var head: String?
    public var upstream: String?
    public var upstreamHead: String?
    public var ahead: Int?
    public var behind: Int?
    public var aheadCommits: [String]?
    public var behindCommits: [String]?
    public var fetchedAt: Date?
    public var scannedAt: Date
    public var workingTree: GitWorkingTreeState

    public init(
        device: String,
        identity: String,
        path: String,
        remoteName: String? = nil,
        remoteURL: String? = nil,
        branch: String? = nil,
        head: String? = nil,
        upstream: String? = nil,
        upstreamHead: String? = nil,
        ahead: Int? = nil,
        behind: Int? = nil,
        aheadCommits: [String]? = nil,
        behindCommits: [String]? = nil,
        fetchedAt: Date? = nil,
        scannedAt: Date = Date(),
        workingTree: GitWorkingTreeState
    ) {
        self.device = device
        self.identity = identity
        self.path = path
        self.remoteName = remoteName
        self.remoteURL = remoteURL
        self.branch = branch
        self.head = head
        self.upstream = upstream
        self.upstreamHead = upstreamHead
        self.ahead = ahead
        self.behind = behind
        self.aheadCommits = aheadCommits
        self.behindCommits = behindCommits
        self.fetchedAt = fetchedAt
        self.scannedAt = scannedAt
        self.workingTree = workingTree
    }

    public var id: String { "\(device)\u{0}\(path)" }
    public var isDetached: Bool { branch == nil && head != nil }
}

public struct ProjectScanIssue: Codable, Equatable, Sendable {
    public var path: String?
    public var message: String

    public init(path: String? = nil, message: String) {
        self.path = path
        self.message = message
    }
}

public struct ProjectDeviceSnapshot: Codable, Equatable, Sendable {
    public var device: String
    public var repositories: [ProjectRepositorySnapshot]
    public var issues: [ProjectScanIssue]

    public init(
        device: String,
        repositories: [ProjectRepositorySnapshot] = [],
        issues: [ProjectScanIssue] = []
    ) {
        self.device = device
        self.repositories = repositories
        self.issues = issues
    }
}

public struct ProjectStatusReport: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var devices: [ProjectDeviceSnapshot]
    public var comparisons: [ProjectComparison]

    public init(
        generatedAt: Date = Date(),
        devices: [ProjectDeviceSnapshot],
        comparisons: [ProjectComparison] = []
    ) {
        self.generatedAt = generatedAt
        self.devices = devices
        self.comparisons = comparisons
    }
}

public struct ProjectComparison: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case ahead
        case branchMismatch
        case diverged
        case headMismatch
        case remoteMismatch
    }

    public var kind: Kind
    public var project: String
    public var devices: [String]
    public var message: String

    public init(kind: Kind, project: String, devices: [String], message: String) {
        self.kind = kind
        self.project = project
        self.devices = devices
        self.message = message
    }

    public var id: String { "\(kind.rawValue)\u{0}\(project)\u{0}\(devices.joined(separator: "\u{0}"))" }
}

public enum ProjectDoctorError: Error, CustomStringConvertible {
    case gitUnavailable(String)
    case notARepository(String)
    case invalidGitOutput(command: String, path: String)
    case invalidRemoteOutput(String)

    public var description: String {
        switch self {
        case .gitUnavailable(let executable):
            return "Git executable is unavailable: \(executable)"
        case .notARepository(let path):
            return "not a Git repository: \(path)"
        case .invalidGitOutput(let command, let path):
            return "Git returned invalid output for '\(command)' in \(path)"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid project scan output"
        }
    }
}

public enum ProjectIdentity {
    public static func normalizedRemoteURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") {
            let path = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            return "file://\(stripGitSuffix(path))"
        }

        if !trimmed.contains("://"), let colon = trimmed.firstIndex(of: ":") {
            let authority = String(trimmed[..<colon])
            let path = String(trimmed[trimmed.index(after: colon)...])
            if !authority.contains("/"), !path.isEmpty {
                let host = authority.split(separator: "@").last.map(String.init) ?? authority
                return normalizedHostPath(host: host, port: nil, path: path)
            }
        }

        guard let components = URLComponents(string: trimmed) else {
            return stripGitSuffix(trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        if components.scheme?.lowercased() == "file", let url = components.url {
            return "file://\(stripGitSuffix(url.standardizedFileURL.path))"
        }
        guard let host = components.host else {
            return stripGitSuffix(trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return normalizedHostPath(host: host, port: components.port, path: components.path)
    }

    private static func normalizedHostPath(host: String, port: Int?, path: String) -> String {
        let authority = host.lowercased() + (port.map { ":\($0)" } ?? "")
        let normalizedPath = stripGitSuffix(path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return normalizedPath.isEmpty ? authority : "\(authority)/\(normalizedPath)"
    }

    private static func stripGitSuffix(_ value: String) -> String {
        var result = value
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        if result.lowercased().hasSuffix(".git") {
            result.removeLast(4)
        }
        return result
    }
}

public struct GitRepositoryInspector {
    private let processRunner: ProcessRunner
    private let gitExecutable: String

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        gitExecutable: String = "/usr/bin/git"
    ) {
        self.processRunner = processRunner
        self.gitExecutable = gitExecutable
    }

    public func repositoryRoot(containing directory: URL) throws -> URL? {
        let result: ProcessResult
        do {
            result = try processRunner.run(
                executable: gitExecutable,
                arguments: ["--no-optional-locks", "-C", directory.path, "rev-parse", "--show-toplevel"],
                check: false
            )
        } catch ProcessRunnerError.launchFailed {
            throw ProjectDoctorError.gitUnavailable(gitExecutable)
        }
        guard result.exitCode == 0, let path = text(result.stdout), !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    public func inspect(
        repositoryRoot: URL,
        device: String,
        scannedAt: Date = Date()
    ) throws -> ProjectRepositorySnapshot {
        guard let root = try self.repositoryRoot(containing: repositoryRoot) else {
            throw ProjectDoctorError.notARepository(repositoryRoot.path)
        }
        let head = gitText(["rev-parse", "HEAD"], in: root)

        let remotes = gitText(["remote"], in: root)?
            .split(whereSeparator: { $0.isNewline })
            .map(String.init)
            .sorted() ?? []
        let remoteName = remotes.contains("origin") ? "origin" : remotes.first
        let remoteURL = remoteName.flatMap { gitText(["remote", "get-url", $0], in: root) }
        let identity = remoteURL.flatMap(ProjectIdentity.normalizedRemoteURL)
            ?? "local:\(root.path)"
        let branch = gitText(["symbolic-ref", "--quiet", "--short", "HEAD"], in: root)
        let upstream = gitText(
            ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
            in: root
        )
        let divergence = upstream.flatMap { _ in
            gitText(["rev-list", "--left-right", "--count", "HEAD...@{upstream}"], in: root)
        }.flatMap(parseDivergence)
        let upstreamHead = upstream.flatMap { _ in gitText(["rev-parse", "@{upstream}"], in: root) }
        let aheadCommits = upstream.map { _ in
            gitLines(["rev-list", "@{upstream}..HEAD"], in: root)
        }
        let behindCommits = upstream.map { _ in
            gitLines(["rev-list", "HEAD..@{upstream}"], in: root)
        }

        return ProjectRepositorySnapshot(
            device: device,
            identity: identity,
            path: root.path,
            remoteName: remoteName,
            remoteURL: remoteURL,
            branch: branch,
            head: head,
            upstream: upstream,
            upstreamHead: upstreamHead,
            ahead: divergence?.ahead,
            behind: divergence?.behind,
            aheadCommits: aheadCommits,
            behindCommits: behindCommits,
            fetchedAt: fetchDate(in: root),
            scannedAt: scannedAt,
            workingTree: workingTree(in: root)
        )
    }

    private func workingTree(in root: URL) -> GitWorkingTreeState {
        var state = GitWorkingTreeState()
        if let result = gitData(
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            in: root
        ) {
            for entryData in result.split(separator: 0) {
                guard entryData.count >= 3, let entry = String(data: entryData, encoding: .utf8) else {
                    continue
                }
                let status = String(entry.prefix(2))
                if status == "??" {
                    state.untracked += 1
                    continue
                }
                let conflictStates: Set<String> = ["DD", "AU", "UD", "UA", "DU", "AA", "UU"]
                if conflictStates.contains(status) {
                    state.conflicted += 1
                    continue
                }
                let characters = Array(status)
                if characters[0] != " " { state.staged += 1 }
                if characters[1] != " " { state.modified += 1 }
            }
        }
        state.stashes = gitText(["reflog", "show", "--format=%gd", "refs/stash"], in: root)?
            .split(whereSeparator: { $0.isNewline })
            .count ?? 0
        return state
    }

    private func fetchDate(in root: URL) -> Date? {
        guard let gitPath = gitText(["rev-parse", "--git-path", "FETCH_HEAD"], in: root) else {
            return nil
        }
        let url = URL.expandedFileURL(path: gitPath, relativeTo: root)
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func gitText(_ arguments: [String], in root: URL) -> String? {
        guard let data = gitData(arguments, in: root) else { return nil }
        return text(data)
    }

    private func gitData(_ arguments: [String], in root: URL) -> Data? {
        guard let result = try? processRunner.run(
            executable: gitExecutable,
            arguments: ["--no-optional-locks", "-C", root.path] + arguments,
            check: false
        ), result.exitCode == 0 else { return nil }
        return result.stdout
    }

    private func gitLines(_ arguments: [String], in root: URL) -> [String] {
        gitText(arguments, in: root)?
            .split(whereSeparator: { $0.isNewline })
            .map(String.init) ?? []
    }

    private func text(_ data: Data) -> String? {
        let value = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private func parseDivergence(_ value: String) -> (ahead: Int, behind: Int)? {
        let fields = value.split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, let ahead = Int(fields[0]), let behind = Int(fields[1]) else {
            return nil
        }
        return (ahead, behind)
    }
}

public struct ProjectDiscoveryService {
    private let fileManager: FileManager
    private let inspector: GitRepositoryInspector

    public init(
        fileManager: FileManager = .default,
        inspector: GitRepositoryInspector = GitRepositoryInspector()
    ) {
        self.fileManager = fileManager
        self.inspector = inspector
    }

    public func discover(
        device: String,
        threadDirectories: [String],
        projectRoots: [String],
        baseURL: URL
    ) -> ProjectDeviceSnapshot {
        var repositoryRoots = Set<String>()
        var issues: [ProjectScanIssue] = []

        for path in Set(threadDirectories) where !path.isEmpty {
            let directory = URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
            guard fileManager.fileExists(atPath: directory.path) else { continue }
            do {
                if let root = try inspector.repositoryRoot(containing: directory) {
                    repositoryRoots.insert(root.path)
                }
            } catch {
                issues.append(ProjectScanIssue(path: directory.path, message: String(describing: error)))
            }
        }

        for path in Set(projectRoots) where !path.isEmpty {
            let root = URL.expandedFileURL(path: path, relativeTo: baseURL).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                issues.append(ProjectScanIssue(path: root.path, message: "configured project root is missing"))
                continue
            }
            do {
                repositoryRoots.formUnion(try repositories(under: root).map(\.path))
            } catch {
                issues.append(ProjectScanIssue(path: root.path, message: String(describing: error)))
            }
        }

        var repositories: [ProjectRepositorySnapshot] = []
        for path in repositoryRoots.sorted() {
            do {
                repositories.append(try inspector.inspect(
                    repositoryRoot: URL(fileURLWithPath: path),
                    device: device
                ))
            } catch {
                issues.append(ProjectScanIssue(path: path, message: String(describing: error)))
            }
        }
        return ProjectDeviceSnapshot(
            device: device,
            repositories: repositories.sorted { $0.path < $1.path },
            issues: issues
        )
    }

    private func repositories(under searchRoot: URL) throws -> Set<URL> {
        if let containing = try inspector.repositoryRoot(containing: searchRoot) {
            return [containing]
        }
        guard let enumerator = fileManager.enumerator(
            at: searchRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        let excludedDirectories: Set<String> = ["node_modules", "Pods", "DerivedData"]
        var result = Set<URL>()
        for case let candidate as URL in enumerator {
            let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true else { continue }
            if values?.isSymbolicLink == true || excludedDirectories.contains(candidate.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let marker = candidate.appendingPathComponent(".git")
            guard fileManager.fileExists(atPath: marker.path) else { continue }
            if let root = try inspector.repositoryRoot(containing: candidate) {
                result.insert(root)
            }
            enumerator.skipDescendants()
        }
        return result
    }
}

public struct ProjectStatusService {
    private let discovery: ProjectDiscoveryService
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        discovery: ProjectDiscoveryService = ProjectDiscoveryService(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.discovery = discovery
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func report(
        configuration: SyncCodexConfiguration,
        index: ThreadIndex,
        projectPathMappings: [ProjectPathMapping],
        baseURL: URL,
        deviceName: String? = nil
    ) -> ProjectStatusReport {
        let devices = configuration.devices.filter { deviceName == nil || $0.name == deviceName }
        let snapshots = devices.map { device in
            var threadDirectories: [String] = []
            var pathIssues: [ProjectScanIssue] = []
            for thread in index.threads where thread.device == device.name && !thread.cwd.isEmpty {
                do {
                    threadDirectories.append(try ProjectPathMappingStore.resolve(
                        path: thread.cwd,
                        device: device.name,
                        mappings: projectPathMappings
                    ))
                } catch {
                    pathIssues.append(ProjectScanIssue(
                        path: thread.cwd,
                        message: String(describing: error)
                    ))
                }
            }

            var snapshot: ProjectDeviceSnapshot
            switch device.kind {
            case .local:
                snapshot = discovery.discover(
                    device: device.name,
                    threadDirectories: threadDirectories,
                    projectRoots: device.projectRoots ?? [],
                    baseURL: baseURL
                )
            case .ssh:
                snapshot = scanRemote(
                    device: device,
                    threadDirectories: threadDirectories,
                    projectRoots: device.projectRoots ?? []
                )
            }
            snapshot.issues = pathIssues + snapshot.issues
            return snapshot
        }
        return ProjectStatusReport(
            devices: snapshots,
            comparisons: comparisons(for: snapshots)
        )
    }

    public func comparisons(for snapshots: [ProjectDeviceSnapshot]) -> [ProjectComparison] {
        let repositories = snapshots.flatMap(\.repositories)
        var comparisons: [ProjectComparison] = []

        let byIdentity = Dictionary(grouping: repositories, by: \.identity)
        for (identity, candidates) in byIdentity {
            let sorted = candidates.sorted { $0.device < $1.device }
            for repository in sorted where (repository.ahead ?? 0) > 0 && (repository.behind ?? 0) > 0 {
                comparisons.append(ProjectComparison(
                    kind: .diverged,
                    project: identity,
                    devices: [repository.device],
                    message: "\(repository.device) has diverged from \(repository.upstream ?? "its upstream")"
                ))
            }
            for leftIndex in sorted.indices {
                for rightIndex in sorted.indices where rightIndex > leftIndex {
                    let left = sorted[leftIndex]
                    let right = sorted[rightIndex]
                    guard left.device != right.device else { continue }
                    let devices = [left.device, right.device]
                    if left.branch != right.branch {
                        comparisons.append(ProjectComparison(
                            kind: .branchMismatch,
                            project: identity,
                            devices: devices,
                            message: "branches differ: \(left.device)=\(left.branch ?? "detached"), \(right.device)=\(right.branch ?? "detached")"
                        ))
                        continue
                    }
                    guard left.head != right.head else { continue }
                    if let distance = aheadDistance(left, from: right) {
                        comparisons.append(ProjectComparison(
                            kind: .ahead,
                            project: identity,
                            devices: devices,
                            message: "\(left.device) is ahead of \(right.device) by \(distance) commit(s)"
                        ))
                    } else if let distance = aheadDistance(right, from: left) {
                        comparisons.append(ProjectComparison(
                            kind: .ahead,
                            project: identity,
                            devices: devices,
                            message: "\(right.device) is ahead of \(left.device) by \(distance) commit(s)"
                        ))
                    } else if left.upstreamHead != nil,
                              left.upstreamHead == right.upstreamHead,
                              left.aheadCommits?.isEmpty == false,
                              right.aheadCommits?.isEmpty == false {
                        comparisons.append(ProjectComparison(
                            kind: .diverged,
                            project: identity,
                            devices: devices,
                            message: "devices contain different commits beyond the same upstream HEAD"
                        ))
                    } else {
                        comparisons.append(ProjectComparison(
                            kind: .headMismatch,
                            project: identity,
                            devices: devices,
                            message: "HEAD differs, but available refs cannot prove ancestry"
                        ))
                    }
                }
            }
        }

        let byLeaf = Dictionary(grouping: repositories) { repositoryLeaf($0).lowercased() }
        for (leaf, candidates) in byLeaf where !leaf.isEmpty {
            let identities = Set(candidates.map(\.identity))
            let devices = Set(candidates.map(\.device))
            guard identities.count > 1, devices.count > 1 else { continue }
            comparisons.append(ProjectComparison(
                kind: .remoteMismatch,
                project: leaf,
                devices: devices.sorted(),
                message: "matching repository names use different identities: \(identities.sorted().joined(separator: ", "))"
            ))
        }

        return comparisons.sorted {
            if $0.project != $1.project { return $0.project < $1.project }
            if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.devices.lexicographicallyPrecedes($1.devices)
        }
    }

    private func aheadDistance(
        _ candidate: ProjectRepositorySnapshot,
        from other: ProjectRepositorySnapshot
    ) -> Int? {
        guard let otherHead = other.head else { return nil }
        if let index = candidate.aheadCommits?.firstIndex(of: otherHead), index > 0 {
            return index
        }
        if let candidateHead = candidate.head,
           let index = other.behindCommits?.firstIndex(of: candidateHead) {
            return index + 1
        }
        return nil
    }

    private func repositoryLeaf(_ repository: ProjectRepositorySnapshot) -> String {
        if !repository.identity.hasPrefix("local:"),
           let leaf = repository.identity.split(separator: "/").last {
            return String(leaf)
        }
        return URL(fileURLWithPath: repository.path).lastPathComponent
    }

    private func scanRemote(
        device: DeviceConfiguration,
        threadDirectories: [String],
        projectRoots: [String]
    ) -> ProjectDeviceSnapshot {
        guard let host = device.host else {
            return ProjectDeviceSnapshot(
                device: device.name,
                issues: [ProjectScanIssue(message: ConfigurationError.missingSSHHost(device.name).description)]
            )
        }
        var parts = [device.executable, "projects", "scan", "--json", "--device", device.name]
        for path in threadDirectories { parts += ["--cwd", path] }
        for path in projectRoots { parts += ["--root", path] }
        let remoteCommand = parts.map(ShellEscaping.quote).joined(separator: " ")
        do {
            let result = try processRunner.run(
                executable: sshExecutable,
                arguments: ["-o", "BatchMode=yes", host, remoteCommand]
            )
            guard var snapshot = try? Serialization.decoder().decode(
                ProjectDeviceSnapshot.self,
                from: result.stdout
            ) else {
                throw ProjectDoctorError.invalidRemoteOutput(device.name)
            }
            snapshot.device = device.name
            snapshot.repositories = snapshot.repositories.map { repository in
                var repository = repository
                repository.device = device.name
                return repository
            }
            return snapshot
        } catch {
            return ProjectDeviceSnapshot(
                device: device.name,
                issues: [ProjectScanIssue(message: String(describing: error))]
            )
        }
    }
}
