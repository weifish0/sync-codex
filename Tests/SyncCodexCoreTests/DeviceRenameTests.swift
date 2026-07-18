import Foundation
import Testing
@testable import SyncCodexCore

@Test func deviceRenameMigratesHubStateAndCreatesPrivateBackups() throws {
    let fixture = try DeviceRenameFixture()
    defer { fixture.remove() }
    let state = fixture.root.appendingPathComponent("state", isDirectory: true)
    let configURL = fixture.root.appendingPathComponent("config.json")
    let configuration = SyncCodexConfiguration(
        stateDirectory: state.path,
        devices: [
            DeviceConfiguration(name: "mini", kind: .local),
            DeviceConfiguration(name: "book", kind: .ssh, host: "book.example"),
        ]
    )
    try ConfigurationStore().write(configuration, to: configURL)
    let thread = ThreadRecord(
        id: "thread",
        device: "book",
        title: "Work",
        cwd: "/Users/book/Developer/project",
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: "/Users/book/.codex/sessions/thread.jsonl"
    )
    try ThreadIndexStore().save(
        ThreadIndex(threads: [thread]),
        configuration: configuration,
        baseURL: fixture.root
    )
    try ProjectPathMappingStore().save(
        ProjectPathMappingState(mappings: [
            ProjectPathMapping(
                device: "book",
                sourcePath: "/Users/book/Developer/old",
                destinationPath: "/Users/book/Developer/new"
            ),
        ]),
        configuration: configuration,
        baseURL: fixture.root
    )
    let handoff = ProjectHandoffRecord(
        handoffID: "handoff",
        status: .forked,
        sourceThreadID: "source",
        destinationThreadID: "destination",
        forkedFromThreadID: "source",
        sourceDevice: "mini",
        targetDevice: "book",
        projectIdentity: "github.com/example/project",
        sourceBranch: "main",
        sourceHead: String(repeating: "1", count: 40),
        sourceUpstreamHead: String(repeating: "0", count: 40),
        targetOriginalHead: String(repeating: "0", count: 40),
        targetRepositoryPath: "/Users/book/Developer/project",
        handoffRef: "refs/sync-codex/handoffs/handoff",
        handoffBranch: "sync-codex/handoff/handoff",
        bundleSHA256: String(repeating: "a", count: 64),
        bundleBytes: 123
    )
    try ProjectHandoffRecordStore().save(
        handoff,
        configuration: configuration,
        baseURL: fixture.root
    )
    try AgentProfileService().save(
        AgentProfileState(
            profiles: [AgentProfile(name: "work", content: "# Work\n")],
            assignments: [
                AgentProfileAssignment(device: "book", profile: "work", overlay: "- Book overlay\n"),
            ]
        ),
        configuration: configuration,
        baseURL: fixture.root
    )
    let agentsDirectory = state.appendingPathComponent("agents", isDirectory: true)
    try FileManager.default.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)
    let oldPair = fixture.pairID("mini", "book")
    let newPair = fixture.pairID("mini", "laptop")
    let oldBase = agentsDirectory.appendingPathComponent("\(oldPair).base.md")
    let oldConflict = agentsDirectory.appendingPathComponent("\(oldPair).conflict.md")
    try Data("base\n".utf8).write(to: oldBase)
    try Data("conflict\n".utf8).write(to: oldConflict)
    let cache = state.appendingPathComponent("scan-cache/book.json")
    try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("cache\n".utf8).write(to: cache)
    let searchCache = state.appendingPathComponent("search-cache/book.json")
    try FileManager.default.createDirectory(
        at: searchCache.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("search cache\n".utf8).write(to: searchCache)

    let service = DeviceRenameService()
    let plan = try service.plan(
        oldName: "book",
        newName: "laptop",
        configurationURL: configURL,
        baseURL: fixture.root
    )
    #expect(plan.readyToApply)
    #expect(plan.affectedThreads == 1)
    #expect(plan.affectedProjectMappings == 1)
    #expect(plan.affectedHandoffRecords == 1)
    #expect(plan.affectedProfileAssignments == 1)
    #expect(plan.agentStateMoves.count == 2)
    #expect(plan.scanCacheMove != nil)
    #expect(plan.searchCacheMove != nil)
    #expect(throws: DeviceRenameError.self) {
        try service.apply(plan, configurationURL: configURL, baseURL: fixture.root, confirmed: false)
    }

    let record = try service.apply(
        plan,
        configurationURL: configURL,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(record.oldName == "book")
    #expect(record.newName == "laptop")
    #expect(record.backups.count == 9)
    let renamedConfiguration = try ConfigurationStore().load(from: configURL)
    #expect(renamedConfiguration.devices.map(\.name) == ["mini", "laptop"])
    let renamedIndex = try ThreadIndexStore().load(
        configuration: renamedConfiguration,
        baseURL: fixture.root
    )
    #expect(renamedIndex.threads[0].device == "laptop")
    let mappings = try ProjectPathMappingStore().load(
        configuration: renamedConfiguration,
        baseURL: fixture.root
    )
    #expect(mappings.mappings[0].device == "laptop")
    let renamedHandoff = try ProjectHandoffRecordStore().load(
        "handoff",
        configuration: renamedConfiguration,
        baseURL: fixture.root
    )
    #expect(renamedHandoff.targetDevice == "laptop")
    let renamedProfiles = try AgentProfileService().load(
        configuration: renamedConfiguration,
        baseURL: fixture.root
    )
    #expect(renamedProfiles.assignments.map(\.device) == ["laptop"])
    #expect(renamedProfiles.assignments[0].overlay == "- Book overlay\n")
    #expect(!FileManager.default.fileExists(atPath: oldBase.path))
    #expect(!FileManager.default.fileExists(atPath: oldConflict.path))
    #expect(try String(contentsOf: agentsDirectory.appendingPathComponent("\(newPair).base.md"), encoding: .utf8) == "base\n")
    #expect(try String(contentsOf: agentsDirectory.appendingPathComponent("\(newPair).conflict.md"), encoding: .utf8) == "conflict\n")
    #expect(!FileManager.default.fileExists(atPath: cache.path))
    #expect(try String(contentsOf: state.appendingPathComponent("scan-cache/laptop.json"), encoding: .utf8) == "cache\n")
    #expect(!FileManager.default.fileExists(atPath: searchCache.path))
    #expect(try String(contentsOf: state.appendingPathComponent("search-cache/laptop.json"), encoding: .utf8) == "search cache\n")
    let manifest = URL(fileURLWithPath: record.backupDirectory).appendingPathComponent("manifest.json")
    #expect(FileManager.default.fileExists(atPath: manifest.path))
    for backup in record.backups {
        let attributes = try FileManager.default.attributesOfItem(atPath: backup.backupPath)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Test func deviceRenameRejectsStalePlansInvalidNamesAndCollisions() throws {
    let fixture = try DeviceRenameFixture()
    defer { fixture.remove() }
    let configURL = fixture.root.appendingPathComponent("config.json")
    let configuration = SyncCodexConfiguration(
        stateDirectory: fixture.root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(name: "mini", kind: .local),
            DeviceConfiguration(name: "book", kind: .local),
        ]
    )
    try ConfigurationStore().write(configuration, to: configURL)
    try ThreadIndexStore().save(
        ThreadIndex(threads: []),
        configuration: configuration,
        baseURL: fixture.root
    )
    let service = DeviceRenameService()
    #expect(throws: DeviceRenameError.self) {
        try service.plan(oldName: "book", newName: "../bad", configurationURL: configURL, baseURL: fixture.root)
    }
    #expect(throws: DeviceRenameError.self) {
        try service.plan(oldName: "book", newName: "mini", configurationURL: configURL, baseURL: fixture.root)
    }
    let plan = try service.plan(
        oldName: "book",
        newName: "laptop",
        configurationURL: configURL,
        baseURL: fixture.root
    )
    try ThreadIndexStore().save(
        ThreadIndex(threads: [
            ThreadRecord(
                id: "new",
                device: "book",
                title: "Changed after plan",
                cwd: "/tmp",
                createdAt: Date(),
                updatedAt: Date(),
                sourceFile: "/tmp/thread.jsonl"
            ),
        ]),
        configuration: configuration,
        baseURL: fixture.root
    )
    #expect(throws: DeviceRenameError.self) {
        try service.apply(plan, configurationURL: configURL, baseURL: fixture.root, confirmed: true)
    }
}

private final class DeviceRenameFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func pairID(_ first: String, _ second: String) -> String {
        let key = [first, second].sorted().joined(separator: "\u{0}")
        return String(ContentHash.sha256(key).prefix(16))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
