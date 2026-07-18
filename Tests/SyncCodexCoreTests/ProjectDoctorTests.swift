import Foundation
import Testing
@testable import SyncCodexCore

@Test func projectIdentityNormalizesCommonRemoteURLForms() {
    let expected = "github.com/OpenAI/sync-codex"

    #expect(ProjectIdentity.normalizedRemoteURL("git@github.com:OpenAI/sync-codex.git") == expected)
    #expect(ProjectIdentity.normalizedRemoteURL("ssh://git@GITHUB.com/OpenAI/sync-codex.git") == expected)
    #expect(ProjectIdentity.normalizedRemoteURL("https://github.com/OpenAI/sync-codex/") == expected)
}

@Test func projectDiscoveryFindsThreadAndConfiguredRootRepositories() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let first = try fixture.makeRepository(named: "first")
    let second = try fixture.makeRepository(named: "second")
    let nested = first.appendingPathComponent("Sources/App", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

    let snapshot = ProjectDiscoveryService().discover(
        device: "mini",
        threadDirectories: [nested.path],
        projectRoots: [second.path],
        baseURL: fixture.root
    )

    #expect(snapshot.issues.isEmpty)
    #expect(snapshot.repositories.count == 2)
    #expect(snapshot.repositories.contains { $0.path == first.resolvingSymlinksInPath().path })
    #expect(snapshot.repositories.contains { $0.path == second.resolvingSymlinksInPath().path })
}

@Test func projectSnapshotReportsGitAndWorkingTreeState() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let repository = try fixture.makeRepository(named: "status")
    try fixture.git(["remote", "add", "origin", "git@github.com:OpenAI/sync-codex.git"], in: repository)
    try fixture.git(["update-ref", "refs/remotes/origin/main", "HEAD"], in: repository)
    try fixture.git(["branch", "--set-upstream-to=origin/main", "main"], in: repository)

    let aheadFile = repository.appendingPathComponent("ahead.txt")
    try Data("ahead\n".utf8).write(to: aheadFile)
    try fixture.git(["add", "ahead.txt"], in: repository)
    try fixture.git(["commit", "-m", "ahead"], in: repository)

    let readme = repository.appendingPathComponent("README.md")
    try Data("stash me\n".utf8).write(to: readme)
    try fixture.git(["stash", "push", "-m", "saved work"], in: repository)

    let staged = repository.appendingPathComponent("staged.txt")
    try Data("staged\n".utf8).write(to: staged)
    try fixture.git(["add", "staged.txt"], in: repository)
    try Data("staged and modified\n".utf8).write(to: staged)
    try Data("untracked\n".utf8).write(to: repository.appendingPathComponent("untracked.txt"))
    try Data().write(to: repository.appendingPathComponent(".git/FETCH_HEAD"))
    let index = repository.appendingPathComponent(".git/index")
    let preservedIndexDate = Date(timeIntervalSince1970: 123456)
    try FileManager.default.setAttributes(
        [.modificationDate: preservedIndexDate],
        ofItemAtPath: index.path
    )

    let snapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: repository,
        device: "mini"
    )

    #expect(snapshot.identity == "github.com/OpenAI/sync-codex")
    #expect(snapshot.remoteName == "origin")
    #expect(snapshot.remoteURL == "git@github.com:OpenAI/sync-codex.git")
    #expect(snapshot.branch == "main")
    #expect(snapshot.head?.count == 40)
    #expect(snapshot.upstream == "origin/main")
    #expect(snapshot.ahead == 1)
    #expect(snapshot.behind == 0)
    #expect(snapshot.fetchedAt != nil)
    #expect(snapshot.workingTree.staged == 1)
    #expect(snapshot.workingTree.modified == 1)
    #expect(snapshot.workingTree.untracked == 1)
    #expect(snapshot.workingTree.stashes == 1)
    #expect(!snapshot.workingTree.isClean)
    let indexAttributes = try FileManager.default.attributesOfItem(atPath: index.path)
    #expect(indexAttributes[.modificationDate] as? Date == preservedIndexDate)
}

@Test func projectSnapshotReportsDetachedHead() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let repository = try fixture.makeRepository(named: "detached")
    try fixture.git(["checkout", "--detach"], in: repository)

    let snapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: repository,
        device: "mini"
    )

    #expect(snapshot.isDetached)
    #expect(snapshot.branch == nil)
}

@Test func projectSnapshotIncludesRepositoryWithoutCommits() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let repository = fixture.root.appendingPathComponent("unborn", isDirectory: true)
    try fixture.git(["init", "-b", "main", repository.path], in: fixture.root)

    let snapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: repository,
        device: "mini"
    )

    #expect(snapshot.branch == "main")
    #expect(snapshot.head == nil)
    #expect(!snapshot.isDetached)
}

@Test func projectStatusKeepsLocalSnapshotWhenRemoteIsOffline() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let repository = try fixture.makeRepository(named: "local")
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local, projectRoots: [repository.path]),
        DeviceConfiguration(name: "book", kind: .ssh, host: "book.invalid"),
    ])
    let staleThread = ThreadRecord(
        id: "stale-thread",
        device: "mini",
        title: "Stale path",
        cwd: "relative/path",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2),
        sourceFile: "/tmp/stale.jsonl"
    )

    let report = ProjectStatusService(sshExecutable: "/usr/bin/false").report(
        configuration: configuration,
        index: ThreadIndex(threads: [staleThread]),
        projectPathMappings: [],
        baseURL: fixture.root
    )

    #expect(report.devices.count == 2)
    #expect(report.devices.first { $0.device == "mini" }?.repositories.count == 1)
    #expect(report.devices.first { $0.device == "mini" }?.issues.count == 1)
    #expect(report.devices.first { $0.device == "book" }?.repositories.isEmpty == true)
    #expect(report.devices.first { $0.device == "book" }?.issues.isEmpty == false)
}

@Test func projectStatusDecodesRemoteSnapshotThroughSSHTransport() throws {
    let fixture = try GitProjectFixture()
    defer { fixture.remove() }
    let expected = ProjectDeviceSnapshot(
        device: "remote-reported-name",
        repositories: [
            ProjectRepositorySnapshot(
                device: "remote-reported-name",
                identity: "github.com/OpenAI/sync-codex",
                path: "/Users/book/Developer/sync-codex",
                remoteName: "origin",
                remoteURL: "git@github.com:OpenAI/sync-codex.git",
                branch: "main",
                head: "0123456789012345678901234567890123456789",
                workingTree: GitWorkingTreeState()
            ),
        ]
    )
    let response = fixture.root.appendingPathComponent("remote-response.json")
    try Serialization.encoder().encode(expected).write(to: response)
    let ssh = fixture.root.appendingPathComponent("fake-ssh")
    let script = "#!/bin/sh\n/bin/cat '\(response.path)'\n"
    try Data(script.utf8).write(to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "book", kind: .ssh, host: "book.example"),
    ])

    let report = ProjectStatusService(sshExecutable: ssh.path).report(
        configuration: configuration,
        index: ThreadIndex(threads: []),
        projectPathMappings: [],
        baseURL: fixture.root
    )

    #expect(report.devices[0].device == "book")
    #expect(report.devices[0].issues.isEmpty)
    #expect(report.devices[0].repositories.count == 1)
    #expect(report.devices[0].repositories[0].device == "book")
    #expect(report.devices[0].repositories[0].identity == "github.com/OpenAI/sync-codex")
}

@Test func projectComparisonsDetectAheadDivergenceBranchesAndRemoteMismatch() {
    let base = String(repeating: "0", count: 40)
    let first = String(repeating: "1", count: 40)
    let second = String(repeating: "2", count: 40)
    let third = String(repeating: "3", count: 40)
    let sharedIdentity = "github.com/example/project"
    let mini = ProjectDeviceSnapshot(device: "mini", repositories: [
        comparisonRepository(
            device: "mini",
            identity: sharedIdentity,
            path: "/Users/mini/project",
            branch: "main",
            head: first,
            upstreamHead: base,
            aheadCommits: [first]
        ),
        comparisonRepository(
            device: "mini",
            identity: "github.com/example/ahead-project",
            path: "/Users/mini/ahead-project",
            branch: "main",
            head: third,
            upstreamHead: base,
            aheadCommits: [third, second]
        ),
        comparisonRepository(
            device: "mini",
            identity: "github.com/example/branch-project",
            path: "/Users/mini/branch-project",
            branch: "main",
            head: first
        ),
    ])
    let book = ProjectDeviceSnapshot(device: "book", repositories: [
        comparisonRepository(
            device: "book",
            identity: sharedIdentity,
            path: "/Users/book/project",
            branch: "main",
            head: second,
            upstreamHead: base,
            aheadCommits: [second]
        ),
        comparisonRepository(
            device: "book",
            identity: "github.com/example/ahead-project",
            path: "/Users/book/ahead-project",
            branch: "main",
            head: second,
            upstreamHead: base,
            aheadCommits: [second]
        ),
        comparisonRepository(
            device: "book",
            identity: "github.com/example/branch-project",
            path: "/Users/book/branch-project",
            branch: "feature",
            head: second
        ),
        comparisonRepository(
            device: "book",
            identity: "git.example.net/other/project",
            path: "/Users/book/project",
            branch: "main",
            head: second
        ),
    ])

    let comparisons = ProjectStatusService().comparisons(for: [mini, book])

    #expect(comparisons.contains { $0.kind == .diverged && $0.project == sharedIdentity })
    #expect(comparisons.contains {
        $0.kind == .ahead
            && $0.project == "github.com/example/ahead-project"
            && $0.message.contains("mini is ahead")
    })
    #expect(comparisons.contains {
        $0.kind == .branchMismatch && $0.project == "github.com/example/branch-project"
    })
    #expect(comparisons.contains { $0.kind == .remoteMismatch && $0.project == "project" })
}

@Test func configurationWithoutProjectRootsRemainsCompatible() throws {
    let data = Data(
        """
        {
          "schemaVersion": 1,
          "stateDirectory": ".sync-codex",
          "devices": [{
            "name": "mini",
            "kind": "local",
            "codexHome": "~/.codex",
            "executable": "sync-codex"
          }]
        }
        """.utf8
    )

    let configuration = try Serialization.decoder().decode(SyncCodexConfiguration.self, from: data)

    #expect(configuration.devices[0].projectRoots == nil)
}

private final class GitProjectFixture {
    let root: URL
    private let runner = ProcessRunner()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func makeRepository(named name: String) throws -> URL {
        let repository = root.appendingPathComponent(name, isDirectory: true)
        try git(["init", "-b", "main", repository.path], in: root)
        try git(["config", "user.name", "Sync Codex Tests"], in: repository)
        try git(["config", "user.email", "sync-codex@example.invalid"], in: repository)
        try Data("initial\n".utf8).write(to: repository.appendingPathComponent("README.md"))
        try git(["add", "README.md"], in: repository)
        try git(["commit", "-m", "initial"], in: repository)
        return repository.resolvingSymlinksInPath()
    }

    func git(_ arguments: [String], in directory: URL) throws {
        _ = try runner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", directory.path] + arguments
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func comparisonRepository(
    device: String,
    identity: String,
    path: String,
    branch: String,
    head: String,
    upstreamHead: String? = nil,
    aheadCommits: [String]? = nil
) -> ProjectRepositorySnapshot {
    ProjectRepositorySnapshot(
        device: device,
        identity: identity,
        path: path,
        branch: branch,
        head: head,
        upstreamHead: upstreamHead,
        aheadCommits: aheadCommits,
        workingTree: GitWorkingTreeState()
    )
}
