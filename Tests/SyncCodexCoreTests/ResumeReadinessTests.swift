import Foundation
import Testing
@testable import SyncCodexCore

@Test func resumeReadinessVerifiesProjectBranchCleanStateAndCommit() throws {
    let fixture = try ResumeReadinessFixture()
    defer { fixture.remove() }
    let repository = try fixture.makePublishedRepository()
    let snapshot = try GitRepositoryInspector().inspect(repositoryRoot: repository, device: "mini")
    let nested = repository.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let thread = fixture.thread(device: "mini", cwd: nested.path, snapshot: snapshot)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
    ])

    let readiness = try ResumeReadinessService().evaluate(
        threadID: thread.id,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [snapshot]),
        ]),
        baseURL: fixture.root
    )

    #expect(readiness.ready)
    #expect(readiness.state == .ready)
    #expect(readiness.repository?.path == repository.path)
    #expect(readiness.commitAvailability?.available == true)
    #expect(readiness.requiredCommit == snapshot.head)
}

@Test func resumeReadinessBlocksMissingCommitDirtyBranchAndIdentityMismatch() throws {
    let fixture = try ResumeReadinessFixture()
    defer { fixture.remove() }
    let repository = try fixture.makePublishedRepository()
    let snapshot = try GitRepositoryInspector().inspect(repositoryRoot: repository, device: "mini")
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
    ])
    let service = ResumeReadinessService()

    var missingCommitThread = fixture.thread(device: "mini", cwd: repository.path, snapshot: snapshot)
    missingCommitThread.gitCommit = String(repeating: "f", count: 40)
    let missingCommit = try service.evaluate(
        threadID: missingCommitThread.id,
        index: ThreadIndex(threads: [missingCommitThread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [snapshot]),
        ]),
        baseURL: fixture.root
    )
    #expect(missingCommit.state == .blocked)
    #expect(missingCommit.commitAvailability?.available == false)
    #expect(missingCommit.issues.contains { $0.contains("required commit") })

    var dirtySnapshot = snapshot
    dirtySnapshot.workingTree.modified = 1
    var wrongBranchSnapshot = dirtySnapshot
    wrongBranchSnapshot.branch = "feature"
    let thread = fixture.thread(device: "mini", cwd: repository.path, snapshot: snapshot)
    let dirtyBranch = try service.evaluate(
        threadID: thread.id,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [wrongBranchSnapshot]),
        ]),
        baseURL: fixture.root
    )
    #expect(dirtyBranch.state == .blocked)
    #expect(dirtyBranch.issues.contains { $0.contains("working tree is dirty") })
    #expect(dirtyBranch.issues.contains { $0.contains("branch mismatch") })

    var mismatchSnapshot = snapshot
    mismatchSnapshot.identity = "github.com/other/project"
    let mismatch = try service.evaluate(
        threadID: thread.id,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [mismatchSnapshot]),
        ]),
        baseURL: fixture.root
    )
    #expect(mismatch.state == .blocked)
    #expect(mismatch.issues.contains { $0.contains("identity mismatch") })
}

@Test func resumeReadinessOffersOwningHostWhenAnotherTargetIsRequested() throws {
    let fixture = try ResumeReadinessFixture()
    defer { fixture.remove() }
    let repository = try fixture.makePublishedRepository()
    let snapshot = try GitRepositoryInspector().inspect(repositoryRoot: repository, device: "mini")
    let thread = fixture.thread(device: "mini", cwd: repository.path, snapshot: snapshot)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .ssh, host: "book.example"),
    ])

    let readiness = try ResumeReadinessService().evaluate(
        threadID: thread.id,
        targetDevice: "book",
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: []),
        baseURL: fixture.root
    )

    #expect(readiness.state == .blocked)
    #expect(readiness.issues.contains { $0.contains("owned by mini") })
    #expect(readiness.owningHostAlternative.device == "mini")
    #expect(readiness.owningHostAlternative.command == "sync-codex resume thread-ready")
}

@Test func cloneAndResumeFlowBecomesReadyOnlyAfterVerifiedClone() throws {
    let fixture = try ResumeReadinessFixture()
    defer { fixture.remove() }
    let source = try fixture.makePublishedRepository()
    let sourceSnapshot = try GitRepositoryInspector().inspect(repositoryRoot: source, device: "mini")
    let bookRoot = fixture.root.appendingPathComponent("book", isDirectory: true)
    try FileManager.default.createDirectory(at: bookRoot, withIntermediateDirectories: true)
    let destination = bookRoot.appendingPathComponent("project", isDirectory: true)
    let thread = fixture.thread(device: "book", cwd: destination.path, snapshot: sourceSnapshot)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local, projectRoots: [bookRoot.path]),
    ])
    let initialStatus = ProjectStatusReport(devices: [
        ProjectDeviceSnapshot(device: "mini", repositories: [sourceSnapshot]),
        ProjectDeviceSnapshot(device: "book"),
    ])
    let readinessService = ResumeReadinessService()
    let missing = try readinessService.evaluate(
        threadID: thread.id,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: initialStatus,
        baseURL: fixture.root
    )
    #expect(missing.state == .missingProject)

    var syncPlan = try ProjectSyncPlanner().plan(
        project: sourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: destination.path,
        configuration: configuration,
        report: initialStatus
    )
    let executor = ProjectSyncExecutor()
    syncPlan = try executor.prepare(syncPlan, configuration: configuration, baseURL: fixture.root)
    let cloned = try executor.apply(
        syncPlan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    let ready = try readinessService.evaluate(
        threadID: thread.id,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectPathMappings: [],
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [sourceSnapshot]),
            ProjectDeviceSnapshot(device: "book", repositories: [cloned]),
        ]),
        baseURL: fixture.root
    )

    #expect(ready.ready)
    #expect(ready.commitAvailability?.available == true)
    #expect(ready.repository?.path == destination.resolvingSymlinksInPath().path)
}

@Test func projectCommitAvailabilityUsesSSHTransport() throws {
    let fixture = try ResumeReadinessFixture()
    defer { fixture.remove() }
    let expected = ProjectCommitAvailability(
        device: "untrusted",
        repositoryPath: "/Users/book/project",
        commit: String(repeating: "1", count: 40),
        available: true
    )
    let response = fixture.root.appendingPathComponent("commit.json")
    try Serialization.encoder().encode(expected).write(to: response)
    let ssh = fixture.root.appendingPathComponent("fake-ssh")
    let script = "#!/bin/sh\n/bin/cat '\(response.path)'\n"
    try Data(script.utf8).write(to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    let device = DeviceConfiguration(name: "book", kind: .ssh, host: "book.example")

    let result = ProjectCommitAvailabilityService(sshExecutable: ssh.path).check(
        device: device,
        repositoryPath: expected.repositoryPath,
        commit: expected.commit,
        baseURL: fixture.root
    )

    #expect(result.available)
    #expect(result.device == "book")
    #expect(result.commit == expected.commit)
}

private final class ResumeReadinessFixture {
    let root: URL
    private let runner = ProcessRunner()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func makePublishedRepository() throws -> URL {
        let remote = root.appendingPathComponent("canonical.git", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try git(["init", "--bare", remote.path], in: root)
        try git(["init", "-b", "main", source.path], in: root)
        try git(["config", "user.name", "Sync Codex Tests"], in: source)
        try git(["config", "user.email", "sync-codex@example.invalid"], in: source)
        try Data("ready\n".utf8).write(to: source.appendingPathComponent("README.md"))
        try git(["add", "README.md"], in: source)
        try git(["commit", "-m", "ready"], in: source)
        try git(["remote", "add", "origin", remote.path], in: source)
        try git(["push", "-u", "origin", "main"], in: source)
        return source.resolvingSymlinksInPath()
    }

    func thread(
        device: String,
        cwd: String,
        snapshot: ProjectRepositorySnapshot
    ) -> ThreadRecord {
        ThreadRecord(
            id: "thread-ready",
            device: device,
            title: "Ready thread",
            cwd: cwd,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            sourceFile: "/tmp/thread-ready.jsonl",
            gitBranch: snapshot.branch,
            gitCommit: snapshot.head,
            gitRepositoryURL: snapshot.remoteURL
        )
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        _ = try runner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", directory.path] + arguments
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
