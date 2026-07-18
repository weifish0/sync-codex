import Foundation
import Testing
@testable import SyncCodexCore

@Test func projectSyncPlansPreflightsClonesAndVerifiesRepository() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let source = try fixture.makePublishedRepository()
    let sourceSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: source,
        device: "mini"
    )
    let cloneRoot = fixture.root.appendingPathComponent("book-projects", isDirectory: true)
    try FileManager.default.createDirectory(at: cloneRoot, withIntermediateDirectories: true)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local, projectRoots: [cloneRoot.path]),
    ])
    let report = ProjectStatusReport(devices: [
        ProjectDeviceSnapshot(device: "mini", repositories: [sourceSnapshot]),
        ProjectDeviceSnapshot(device: "book"),
    ])

    var plan = try ProjectSyncPlanner().plan(
        project: sourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: report
    )
    let destination = cloneRoot.appendingPathComponent("canonical")
    #expect(plan.action == .clone)
    #expect(plan.destinationPath == destination.path)
    #expect(plan.requiresConfirmation)
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    let executor = ProjectSyncExecutor()
    plan = try executor.prepare(plan, configuration: configuration, baseURL: fixture.root)
    #expect(plan.preflight?.ready == true)
    #expect(plan.preflight?.remoteHead == sourceSnapshot.head)
    #expect(plan.readyToApply)
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    #expect(throws: ProjectSyncError.self) {
        try executor.apply(
            plan,
            configuration: configuration,
            baseURL: fixture.root,
            confirmed: false
        )
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))

    let cloned = try executor.apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(cloned.device == "book")
    #expect(cloned.path == destination.resolvingSymlinksInPath().path)
    #expect(cloned.branch == sourceSnapshot.branch)
    #expect(cloned.head == sourceSnapshot.head)
    #expect(cloned.identity == sourceSnapshot.identity)
}

@Test func projectSyncBlocksCommitMissingFromCanonicalRemote() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let source = try fixture.makePublishedRepository()
    try Data("not pushed\n".utf8).write(to: source.appendingPathComponent("local-only.txt"))
    try fixture.git(["add", "local-only.txt"], in: source)
    try fixture.git(["commit", "-m", "local only"], in: source)
    let sourceSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: source,
        device: "mini"
    )
    let cloneRoot = fixture.root.appendingPathComponent("target", isDirectory: true)
    try FileManager.default.createDirectory(at: cloneRoot, withIntermediateDirectories: true)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local, projectRoots: [cloneRoot.path]),
    ])
    let report = ProjectStatusReport(devices: [
        ProjectDeviceSnapshot(device: "mini", repositories: [sourceSnapshot]),
        ProjectDeviceSnapshot(device: "book"),
    ])

    var plan = try ProjectSyncPlanner().plan(
        project: sourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: report
    )
    #expect(plan.warnings.contains { $0.contains("not present in its recorded upstream") })

    plan = try ProjectSyncExecutor().prepare(
        plan,
        configuration: configuration,
        baseURL: fixture.root
    )

    #expect(plan.action == .blocked)
    #expect(plan.preflight?.credentialsAvailable == true)
    #expect(plan.preflight?.expectedCommitAvailable == false)
    #expect(plan.blockers.contains { $0.contains("unpushed or stale commits") })
}

@Test func projectClonePreflightRejectsExistingDestinationAndMissingRoot() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let source = try fixture.makePublishedRepository()
    let snapshot = try GitRepositoryInspector().inspect(repositoryRoot: source, device: "mini")
    let existing = fixture.root.appendingPathComponent("existing", isDirectory: true)
    try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
    let service = ProjectCloneService()

    let existingResult = try service.preflight(
        remoteURL: snapshot.remoteURL!,
        destinationPath: existing.path,
        branch: snapshot.branch!,
        expectedHead: snapshot.head!,
        baseURL: fixture.root
    )
    #expect(!existingResult.destinationAvailable)
    #expect(existingResult.issues.contains { $0.contains("already exists") })

    let missingDestination = fixture.root.appendingPathComponent("missing/root/project")
    let missingResult = try service.preflight(
        remoteURL: snapshot.remoteURL!,
        destinationPath: missingDestination.path,
        branch: snapshot.branch!,
        expectedHead: snapshot.head!,
        baseURL: fixture.root
    )
    #expect(!missingResult.cloneRootExists)
    #expect(missingResult.issues.contains { $0.contains("clone root does not exist") })
}

@Test func projectSyncUsesSSHForRemotePreflightAndApply() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let preflight = ProjectClonePreflight(
        cloneRoot: "/Users/book/Developer",
        destinationPath: "/Users/book/Developer/project",
        cloneRootExists: true,
        cloneRootWritable: true,
        destinationAvailable: true,
        credentialsAvailable: true,
        branchAvailable: true,
        remoteHead: String(repeating: "1", count: 40),
        expectedCommitAvailable: true
    )
    let snapshot = ProjectRepositorySnapshot(
        device: "untrusted-remote-name",
        identity: "github.com/example/project",
        path: "/Users/book/Developer/project",
        remoteName: "origin",
        remoteURL: "git@github.com:example/project.git",
        branch: "main",
        head: String(repeating: "1", count: 40),
        workingTree: GitWorkingTreeState()
    )
    let preflightFile = fixture.root.appendingPathComponent("preflight.json")
    let snapshotFile = fixture.root.appendingPathComponent("snapshot.json")
    try Serialization.encoder().encode(preflight).write(to: preflightFile)
    try Serialization.encoder().encode(snapshot).write(to: snapshotFile)
    let ssh = fixture.root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        case "$*" in
          *clone-preflight*) /bin/cat '\(preflightFile.path)' ;;
          *clone-apply*) /bin/cat '\(snapshotFile.path)' ;;
          *) exit 2 ;;
        esac
        """
    try Data((script + "\n").utf8).write(to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(
            name: "book",
            kind: .ssh,
            host: "book.example",
            executable: "/Users/book/bin/sync-codex"
        ),
    ])
    var plan = ProjectSyncPlan(
        action: .clone,
        project: snapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        destinationPath: preflight.destinationPath,
        remoteURL: snapshot.remoteURL,
        branch: snapshot.branch,
        expectedHead: snapshot.head,
        requiresConfirmation: true
    )
    let executor = ProjectSyncExecutor(sshExecutable: ssh.path)

    plan = try executor.prepare(plan, configuration: configuration, baseURL: fixture.root)
    #expect(plan.preflight == preflight)
    #expect(plan.readyToApply)

    let result = try executor.apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(result.device == "book")
    #expect(result.identity == snapshot.identity)
}

@Test func projectSyncFastForwardsCleanBehindRepositoryWithoutMerge() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let source = try fixture.makePublishedRepository()
    let target = try fixture.clonePublishedRepository(named: "target")
    try fixture.commitAndPush("remote update\n", named: "remote.txt", in: source)
    try fixture.git(["fetch", "origin"], in: target)
    let sourceSnapshot = try GitRepositoryInspector().inspect(repositoryRoot: source, device: "mini")
    let targetSnapshot = try GitRepositoryInspector().inspect(repositoryRoot: target, device: "book")
    #expect(targetSnapshot.ahead == 0)
    #expect(targetSnapshot.behind == 1)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local),
    ])
    let report = ProjectStatusReport(devices: [
        ProjectDeviceSnapshot(device: "mini", repositories: [sourceSnapshot]),
        ProjectDeviceSnapshot(device: "book", repositories: [targetSnapshot]),
    ])

    var plan = try ProjectSyncPlanner().plan(
        project: sourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: report
    )
    #expect(plan.action == .fastForward)
    #expect(plan.targetCurrentHead == targetSnapshot.head)
    let fetchHead = target.appendingPathComponent(".git/FETCH_HEAD")
    let preservedFetchDate = Date(timeIntervalSince1970: 234567)
    try FileManager.default.setAttributes(
        [.modificationDate: preservedFetchDate],
        ofItemAtPath: fetchHead.path
    )

    let executor = ProjectSyncExecutor()
    plan = try executor.prepare(plan, configuration: configuration, baseURL: fixture.root)
    #expect(plan.fastForwardPreflight?.ready == true)
    #expect(plan.fastForwardPreflight?.ancestryVerified == true)
    #expect(plan.readyToApply)
    #expect(try fixture.head(in: target) == targetSnapshot.head)
    let fetchAttributes = try FileManager.default.attributesOfItem(atPath: fetchHead.path)
    #expect(fetchAttributes[.modificationDate] as? Date == preservedFetchDate)

    #expect(throws: ProjectSyncError.self) {
        try executor.apply(
            plan,
            configuration: configuration,
            baseURL: fixture.root,
            confirmed: false
        )
    }
    #expect(try fixture.head(in: target) == targetSnapshot.head)

    let updated = try executor.apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(updated.branch == "main")
    #expect(updated.head == sourceSnapshot.head)
    #expect(updated.identity == sourceSnapshot.identity)
    #expect(updated.upstream == "origin/main")
    #expect(updated.workingTree.isClean)
    #expect(try fixture.head(in: target) == sourceSnapshot.head)
}

@Test func projectSyncBlocksDirtyDivergedAndRemoteMismatchTargets() throws {
    let dirtyFixture = try ProjectSyncFixture()
    defer { dirtyFixture.remove() }
    let dirtySource = try dirtyFixture.makePublishedRepository()
    let dirtyTarget = try dirtyFixture.clonePublishedRepository(named: "target")
    try dirtyFixture.commitAndPush("remote update\n", named: "remote.txt", in: dirtySource)
    try dirtyFixture.git(["fetch", "origin"], in: dirtyTarget)
    try Data("dirty\n".utf8).write(to: dirtyTarget.appendingPathComponent("README.md"))
    let dirtySourceSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: dirtySource,
        device: "mini"
    )
    let dirtyTargetSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: dirtyTarget,
        device: "book"
    )
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .local),
    ])
    let dirtyPlan = try ProjectSyncPlanner().plan(
        project: dirtySourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [dirtySourceSnapshot]),
            ProjectDeviceSnapshot(device: "book", repositories: [dirtyTargetSnapshot]),
        ])
    )
    #expect(dirtyPlan.action == .blocked)
    #expect(dirtyPlan.blockers.contains { $0.contains("working tree is dirty") })

    try dirtyFixture.git(["stash", "push", "-m", "saved dirty state"], in: dirtyTarget)
    let stashedTargetSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: dirtyTarget,
        device: "book"
    )
    #expect(stashedTargetSnapshot.workingTree.isClean)
    #expect(stashedTargetSnapshot.workingTree.stashes == 1)
    let stashedPlan = try ProjectSyncPlanner().plan(
        project: dirtySourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [dirtySourceSnapshot]),
            ProjectDeviceSnapshot(device: "book", repositories: [stashedTargetSnapshot]),
        ])
    )
    #expect(stashedPlan.action == .blocked)
    #expect(stashedPlan.blockers.contains { $0.contains("stash") })

    let divergedFixture = try ProjectSyncFixture()
    defer { divergedFixture.remove() }
    let divergedSource = try divergedFixture.makePublishedRepository()
    let divergedTarget = try divergedFixture.clonePublishedRepository(named: "target")
    try divergedFixture.commitAndPush("source\n", named: "source.txt", in: divergedSource)
    try divergedFixture.commit("target\n", named: "target.txt", in: divergedTarget)
    try divergedFixture.git(["fetch", "origin"], in: divergedTarget)
    let divergedSourceSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: divergedSource,
        device: "mini"
    )
    let divergedTargetSnapshot = try GitRepositoryInspector().inspect(
        repositoryRoot: divergedTarget,
        device: "book"
    )
    #expect(divergedTargetSnapshot.ahead == 1)
    #expect(divergedTargetSnapshot.behind == 1)
    let divergedPlan = try ProjectSyncPlanner().plan(
        project: divergedSourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [divergedSourceSnapshot]),
            ProjectDeviceSnapshot(device: "book", repositories: [divergedTargetSnapshot]),
        ])
    )
    #expect(divergedPlan.action == .blocked)
    #expect(divergedPlan.blockers.contains { $0.contains("diverged") })

    var mismatch = divergedTargetSnapshot
    mismatch.identity = "git.example.invalid/other/canonical"
    let mismatchPlan = try ProjectSyncPlanner().plan(
        project: divergedSourceSnapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        requestedDestination: nil,
        configuration: configuration,
        report: ProjectStatusReport(devices: [
            ProjectDeviceSnapshot(device: "mini", repositories: [divergedSourceSnapshot]),
            ProjectDeviceSnapshot(device: "book", repositories: [mismatch]),
        ])
    )
    #expect(mismatchPlan.action == .blocked)
    #expect(mismatchPlan.blockers.contains { $0.contains("remote mismatch") })
}

@Test func projectSyncUsesSSHForRemoteFastForwardPreflightAndApply() throws {
    let fixture = try ProjectSyncFixture()
    defer { fixture.remove() }
    let oldHead = String(repeating: "0", count: 40)
    let newHead = String(repeating: "1", count: 40)
    let preflight = ProjectFastForwardPreflight(
        repositoryPath: "/Users/book/Developer/project",
        credentialsAvailable: true,
        branchAvailable: true,
        remoteHead: newHead,
        identityMatches: true,
        branchMatches: true,
        currentHeadMatches: true,
        workingTreeClean: true,
        stashEmpty: true,
        expectedCommitPresent: true,
        ancestryVerified: true
    )
    let snapshot = ProjectRepositorySnapshot(
        device: "untrusted-remote-name",
        identity: "github.com/example/project",
        path: preflight.repositoryPath,
        remoteName: "origin",
        remoteURL: "git@github.com:example/project.git",
        branch: "main",
        head: newHead,
        workingTree: GitWorkingTreeState()
    )
    let preflightFile = fixture.root.appendingPathComponent("ff-preflight.json")
    let snapshotFile = fixture.root.appendingPathComponent("ff-snapshot.json")
    try Serialization.encoder().encode(preflight).write(to: preflightFile)
    try Serialization.encoder().encode(snapshot).write(to: snapshotFile)
    let ssh = fixture.root.appendingPathComponent("fake-ssh-ff")
    let script = """
        #!/bin/sh
        case "$*" in
          *fast-forward-preflight*) /bin/cat '\(preflightFile.path)' ;;
          *fast-forward-apply*) /bin/cat '\(snapshotFile.path)' ;;
          *) exit 2 ;;
        esac
        """
    try Data((script + "\n").utf8).write(to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(
            name: "book",
            kind: .ssh,
            host: "book.example",
            executable: "/Users/book/bin/sync-codex"
        ),
    ])
    var plan = ProjectSyncPlan(
        action: .fastForward,
        project: snapshot.identity,
        sourceDevice: "mini",
        targetDevice: "book",
        destinationPath: snapshot.path,
        remoteURL: snapshot.remoteURL,
        branch: snapshot.branch,
        expectedHead: newHead,
        targetCurrentHead: oldHead,
        requiresConfirmation: true
    )
    let executor = ProjectSyncExecutor(sshExecutable: ssh.path)

    plan = try executor.prepare(plan, configuration: configuration, baseURL: fixture.root)
    #expect(plan.fastForwardPreflight == preflight)
    #expect(plan.readyToApply)
    let result = try executor.apply(
        plan,
        configuration: configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(result.device == "book")
    #expect(result.head == newHead)
}

private final class ProjectSyncFixture {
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
        try Data("published\n".utf8).write(to: source.appendingPathComponent("README.md"))
        try git(["add", "README.md"], in: source)
        try git(["commit", "-m", "published"], in: source)
        try git(["remote", "add", "origin", remote.path], in: source)
        try git(["push", "-u", "origin", "main"], in: source)
        return source.resolvingSymlinksInPath()
    }

    func clonePublishedRepository(named name: String) throws -> URL {
        let destination = root.appendingPathComponent(name, isDirectory: true)
        let remote = root.appendingPathComponent("canonical.git", isDirectory: true)
        try git(["clone", "--branch", "main", remote.path, destination.path], in: root)
        try git(["config", "user.name", "Sync Codex Tests"], in: destination)
        try git(["config", "user.email", "sync-codex@example.invalid"], in: destination)
        return destination.resolvingSymlinksInPath()
    }

    func commitAndPush(_ content: String, named name: String, in repository: URL) throws {
        try commit(content, named: name, in: repository)
        try git(["push", "origin", "main"], in: repository)
    }

    func commit(_ content: String, named name: String, in repository: URL) throws {
        try Data(content.utf8).write(to: repository.appendingPathComponent(name))
        try git(["add", name], in: repository)
        try git(["commit", "-m", "add \(name)"], in: repository)
    }

    func head(in repository: URL) throws -> String {
        let result = try runner.run(
            executable: "/usr/bin/git",
            arguments: ["-C", repository.path, "rev-parse", "HEAD"]
        )
        return String(data: result.stdout, encoding: .utf8)!
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
