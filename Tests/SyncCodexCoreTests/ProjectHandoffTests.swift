import Foundation
import Testing
@testable import SyncCodexCore

@Test func projectHandoffTransfersUnpushedCommitsForksThreadAndRecordsTrace() throws {
    let fixture = try ProjectHandoffFixture()
    defer { fixture.remove() }
    let repositories = try fixture.makeRepositories()
    try fixture.commit("local only\n", named: "handoff.txt", in: repositories.source)
    let source = try GitRepositoryInspector().inspect(repositoryRoot: repositories.source, device: "mini")
    let target = try GitRepositoryInspector().inspect(repositoryRoot: repositories.target, device: "book")
    let rollout = fixture.root.appendingPathComponent("source-thread.jsonl")
    try Data("{\"type\":\"session_meta\"}\n".utf8).write(to: rollout)
    let threadID = "01900000-0000-7000-8000-000000000001"
    let destinationID = "01900000-0000-7000-8000-000000000002"
    let fakeCodex = try fixture.fakeCodex(sourceThreadID: threadID, destinationThreadID: destinationID)
    let targetCodexHome = fixture.root.appendingPathComponent("book-codex", isDirectory: true)
    try FileManager.default.createDirectory(at: targetCodexHome, withIntermediateDirectories: true)
    let configuration = SyncCodexConfiguration(
        stateDirectory: fixture.root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(name: "mini", kind: .local),
            DeviceConfiguration(
                name: "book",
                kind: .local,
                codexHome: targetCodexHome.path,
                codexExecutable: fakeCodex.path
            ),
        ]
    )
    let thread = ThreadRecord(
        id: threadID,
        device: "mini",
        title: "Unpushed work",
        cwd: repositories.source.path,
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: rollout.path,
        gitBranch: source.branch,
        gitCommit: source.head,
        gitRepositoryURL: source.remoteURL
    )
    let index = ThreadIndex(threads: [thread])
    let report = ProjectStatusReport(devices: [
        ProjectDeviceSnapshot(device: "mini", repositories: [source]),
        ProjectDeviceSnapshot(device: "book", repositories: [target]),
    ])
    let plan = try ProjectHandoffPlanner().plan(
        threadID: threadID,
        targetDevice: "book",
        index: index,
        configuration: configuration,
        projectStatus: report
    )
    #expect(plan.action == .transfer)
    #expect(plan.unpushedCommitCount == 1)
    #expect(plan.sourceUpstreamHead == target.head)
    #expect(plan.targetOriginalHead == target.head)
    #expect(plan.handoffBranch.hasPrefix("sync-codex/handoff/"))

    #expect(throws: ProjectHandoffError.self) {
        try ProjectHandoffExecutor(verifyPersistedSession: false).apply(
            plan,
            configuration: configuration,
            baseURL: fixture.root,
            confirmed: false
        )
    }
    #expect(try fixture.gitText(["rev-parse", "--abbrev-ref", "HEAD"], in: repositories.target) == "main")

    let record = try ProjectHandoffExecutor(verifyPersistedSession: false).apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(record.status == .forked)
    #expect(record.destinationThreadID == destinationID)
    #expect(record.forkedFromThreadID == threadID)
    #expect(record.sourceHead == source.head)
    #expect(record.bundleBytes > 0)
    #expect(record.bundleSHA256.count == 64)
    #expect(try fixture.gitText(["rev-parse", "--abbrev-ref", "HEAD"], in: repositories.target) == plan.handoffBranch)
    #expect(try fixture.gitText(["rev-parse", "HEAD"], in: repositories.target) == source.head)
    #expect(try fixture.gitText(["rev-parse", "main"], in: repositories.target) == target.head)
    #expect(try fixture.gitText(["rev-parse", plan.handoffRef], in: repositories.target) == source.head)

    let stored = try ProjectHandoffRecordStore().load(
        plan.handoffID,
        configuration: configuration,
        baseURL: fixture.root
    )
    #expect(stored.handoffID == record.handoffID)
    #expect(stored.status == record.status)
    #expect(stored.destinationThreadID == record.destinationThreadID)
    #expect(stored.bundleSHA256 == record.bundleSHA256)
    let recordURL = ProjectHandoffRecordStore().recordURL(
        plan.handoffID,
        configuration: configuration,
        baseURL: fixture.root
    )
    let attributes = try FileManager.default.attributesOfItem(atPath: recordURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func gitBundleHandoffRejectsCorruptionAndTargetDriftBeforeMutation() throws {
    let fixture = try ProjectHandoffFixture()
    defer { fixture.remove() }
    let repositories = try fixture.makeRepositories()
    try fixture.commit("one\n", named: "one.txt", in: repositories.source)
    let source = try GitRepositoryInspector().inspect(repositoryRoot: repositories.source, device: "mini")
    let target = try GitRepositoryInspector().inspect(repositoryRoot: repositories.target, device: "book")
    let service = GitBundleHandoffService()
    let artifact = try service.create(
        repositoryPath: repositories.source.path,
        branch: source.branch!,
        upstream: source.upstream!,
        expectedHead: source.head!,
        prerequisiteHead: source.upstreamHead!,
        requiredCommit: source.head!,
        baseURL: fixture.root
    )
    var corrupted = artifact.data
    corrupted[corrupted.startIndex] ^= 0xff
    #expect(throws: ProjectHandoffError.self) {
        try service.apply(
            bundleData: corrupted,
            repositoryPath: repositories.target.path,
            device: "book",
            expectedIdentity: target.identity,
            sourceBranch: source.branch!,
            expectedSourceHead: source.head!,
            prerequisiteHead: source.upstreamHead!,
            targetOriginalHead: target.head!,
            requiredCommit: source.head!,
            handoffRef: "refs/sync-codex/handoffs/corrupt",
            handoffBranch: "sync-codex/handoff/corrupt",
            expectedSHA256: artifact.manifest.bundleSHA256,
            baseURL: fixture.root,
            confirmed: true
        )
    }
    #expect(try fixture.gitText(["rev-parse", "--abbrev-ref", "HEAD"], in: repositories.target) == "main")
    try Data("dirty\n".utf8).write(to: repositories.target.appendingPathComponent("dirty.txt"))
    #expect(throws: ProjectHandoffError.self) {
        try service.apply(
            bundleData: artifact.data,
            repositoryPath: repositories.target.path,
            device: "book",
            expectedIdentity: target.identity,
            sourceBranch: source.branch!,
            expectedSourceHead: source.head!,
            prerequisiteHead: source.upstreamHead!,
            targetOriginalHead: target.head!,
            requiredCommit: source.head!,
            handoffRef: "refs/sync-codex/handoffs/dirty",
            handoffBranch: "sync-codex/handoff/dirty",
            expectedSHA256: artifact.manifest.bundleSHA256,
            baseURL: fixture.root,
            confirmed: true
        )
    }
    #expect(try fixture.gitText(["rev-parse", "HEAD"], in: repositories.target) == target.head)
}

@Test func projectHandoffPlannerBlocksUnsafeRepositoryStates() throws {
    let fixture = try ProjectHandoffFixture()
    defer { fixture.remove() }
    let repositories = try fixture.makeRepositories()
    try fixture.commit("local\n", named: "local.txt", in: repositories.source)
    try Data("dirty\n".utf8).write(to: repositories.target.appendingPathComponent("dirty.txt"))
    let source = try GitRepositoryInspector().inspect(repositoryRoot: repositories.source, device: "mini")
    let target = try GitRepositoryInspector().inspect(repositoryRoot: repositories.target, device: "book")
    let thread = ThreadRecord(
        id: "thread",
        device: "mini",
        title: "Work",
        cwd: repositories.source.path,
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: fixture.root.appendingPathComponent("thread.jsonl").path,
        gitCommit: source.head,
        gitRepositoryURL: source.remoteURL
    )
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local),
    ])
    let plan = try ProjectHandoffPlanner().plan(
        threadID: thread.id,
        targetDevice: "book",
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        projectStatus: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [source]),
            ProjectDeviceSnapshot(device: "book", repositories: [target]),
        ])
    )
    #expect(plan.action == .blocked)
    #expect(plan.blockers.contains { $0.contains("target working tree is dirty") })
}

@Test func projectHandoffUsesSSHForBundleRolloutAndNativeForkOperations() throws {
    let fixture = try ProjectHandoffFixture()
    defer { fixture.remove() }
    let sourceHead = String(repeating: "1", count: 40)
    let baseHead = String(repeating: "0", count: 40)
    let sourceThread = "01900000-0000-7000-8000-000000000010"
    let destinationThread = "01900000-0000-7000-8000-000000000011"
    let bundleData = Data("fake verified bundle".utf8)
    let bundleFile = fixture.root.appendingPathComponent("bundle.bin")
    let rolloutFile = fixture.root.appendingPathComponent("rollout.jsonl")
    let applyFile = fixture.root.appendingPathComponent("apply.json")
    let forkFile = fixture.root.appendingPathComponent("fork.json")
    try bundleData.write(to: bundleFile)
    try Data("{\"type\":\"session_meta\"}\n".utf8).write(to: rolloutFile)
    let repository = ProjectRepositorySnapshot(
        device: "book",
        identity: "github.com/example/project",
        path: "/Users/book/Developer/project",
        branch: "sync-codex/handoff/ssh-test",
        head: sourceHead,
        workingTree: GitWorkingTreeState()
    )
    let applyResult = GitBundleApplyResult(
        manifest: GitBundleManifest(
            sourceBranch: "main",
            sourceHead: sourceHead,
            prerequisiteHead: baseHead,
            bundleSHA256: "unused",
            bundleBytes: bundleData.count
        ),
        repository: repository,
        handoffRef: "refs/sync-codex/handoffs/ssh-test",
        handoffBranch: repository.branch!,
        requiredCommitAvailable: true
    )
    let forkResult = CodexThreadForkResult(
        sourceThreadID: sourceThread,
        destinationThreadID: destinationThread,
        forkedFromThreadID: sourceThread,
        workingDirectory: repository.path,
        persisted: true
    )
    try Serialization.encoder().encode(applyResult).write(to: applyFile)
    try Serialization.encoder().encode(forkResult).write(to: forkFile)
    let fakeSSH = fixture.root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        case "$*" in
          *bundle-create*) /bin/cat '\(bundleFile.path)' ;;
          *bundle-apply*) /bin/cat '\(applyFile.path)' ;;
          *thread-export*) /bin/cat '\(rolloutFile.path)' ;;
          *thread-fork*) /bin/cat '\(forkFile.path)' ;;
          *) exit 2 ;;
        esac
        """
    try Data((script + "\n").utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let source = DeviceConfiguration(
        name: "mini",
        kind: .ssh,
        host: "mini.example",
        executable: "/Users/mini/bin/sync-codex"
    )
    let target = DeviceConfiguration(
        name: "book",
        kind: .ssh,
        host: "book.example",
        executable: "/Users/book/bin/sync-codex"
    )
    let configuration = SyncCodexConfiguration(
        stateDirectory: fixture.root.appendingPathComponent("state").path,
        devices: [source, target]
    )
    let plan = ProjectHandoffPlan(
        action: .transfer,
        handoffID: "ssh-test",
        sourceThreadID: sourceThread,
        sourceRolloutPath: "/Users/mini/.codex/sessions/source.jsonl",
        sourceDevice: source.name,
        targetDevice: target.name,
        projectIdentity: repository.identity,
        sourceRepositoryPath: "/Users/mini/Developer/project",
        targetRepositoryPath: repository.path,
        sourceBranch: "main",
        sourceHead: sourceHead,
        sourceUpstream: "origin/main",
        sourceUpstreamHead: baseHead,
        threadRequiredCommit: sourceHead,
        targetOriginalHead: baseHead,
        handoffRef: applyResult.handoffRef,
        handoffBranch: applyResult.handoffBranch,
        targetWorkingDirectory: repository.path,
        unpushedCommitCount: 1
    )
    let executor = ProjectHandoffExecutor(
        rolloutService: ThreadRolloutTransferService(sshExecutable: fakeSSH.path),
        forkService: CodexThreadForkService(sshExecutable: fakeSSH.path),
        processRunner: ProcessRunner(),
        sshExecutable: fakeSSH.path
    )
    let record = try executor.apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(record.status == .forked)
    #expect(record.destinationThreadID == destinationThread)
    #expect(record.bundleBytes == bundleData.count)
    #expect(record.bundleSHA256.count == 64)
}

private final class ProjectHandoffFixture {
    let root: URL
    private let runner = ProcessRunner()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func makeRepositories() throws -> (source: URL, target: URL) {
        let remote = root.appendingPathComponent("canonical.git", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let target = root.appendingPathComponent("target", isDirectory: true)
        try git(["init", "--bare", remote.path], in: root)
        try git(["init", "-b", "main", source.path], in: root)
        try configure(source)
        try Data("published\n".utf8).write(to: source.appendingPathComponent("README.md"))
        try git(["add", "README.md"], in: source)
        try git(["commit", "-m", "published"], in: source)
        try git(["remote", "add", "origin", remote.path], in: source)
        try git(["push", "-u", "origin", "main"], in: source)
        try git(["clone", "--branch", "main", remote.path, target.path], in: root)
        try configure(target)
        return (source.resolvingSymlinksInPath(), target.resolvingSymlinksInPath())
    }

    func commit(_ content: String, named name: String, in repository: URL) throws {
        try Data(content.utf8).write(to: repository.appendingPathComponent(name))
        try git(["add", name], in: repository)
        try git(["commit", "-m", "add \(name)"], in: repository)
    }

    func fakeCodex(sourceThreadID: String, destinationThreadID: String) throws -> URL {
        let executable = root.appendingPathComponent("fake-codex")
        let script = """
            #!/bin/sh
            /bin/echo '{"id":1,"result":{}}'
            /bin/echo '{"id":2,"result":{"thread":{"id":"\(destinationThreadID)","forkedFromId":"\(sourceThreadID)"}}}'
            """
        try Data((script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    func gitText(_ arguments: [String], in repository: URL) throws -> String {
        let result = try runner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repository.path] + arguments
        )
        return String(data: result.stdout, encoding: .utf8)!
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func configure(_ repository: URL) throws {
        try git(["config", "user.name", "Sync Codex Tests"], in: repository)
        try git(["config", "user.email", "sync-codex@example.invalid"], in: repository)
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
