import Foundation
import Testing
@testable import SyncCodexCore

@Test func threadFullTextSearchIndexesConversationMessagesButNotToolOutput() throws {
    let root = try threadSearchTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("thread.jsonl")
    let content = """
        {"type":"session_meta","payload":{"id":"thread","cwd":"/tmp/project"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Find the cobalt needle in this message"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"The cobalt needle appears again"}}
        {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"A third cobalt needle"}]}}
        {"type":"response_item","payload":{"type":"custom_tool_call_output","output":"tool-only-secret"}}

        """
    try Data(content.utf8).write(to: file)
    let record = ThreadRecord(
        id: "thread",
        device: "mini",
        title: "Search experiment",
        cwd: "/tmp/project",
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: file.path,
        gitRepositoryURL: "git@github.com:Example/Search.git"
    )
    let cache = root.appendingPathComponent("state/search.json")
    let indexer = ThreadFullTextIndexer()
    let matches = try indexer.search(records: [record], query: "COBALT needle", cacheURL: cache)
    #expect(matches.count == 1)
    #expect(matches[0].threadID == record.id)
    #expect(matches[0].score == 3)
    #expect(matches[0].snippets.count == 3)
    #expect(matches[0].projectIdentity == "github.com/Example/Search")
    #expect(try indexer.search(records: [record], query: "tool-only-secret", cacheURL: cache).isEmpty)
    let attributes = try FileManager.default.attributesOfItem(atPath: cache.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"fresh incremental phrase\"}}\n".utf8))
    try handle.close()
    #expect(try indexer.search(records: [record], query: "fresh incremental", cacheURL: cache).count == 1)
}

@Test func threadProjectGroupsCombineCanonicalRepositoryAcrossDevicesAndRespectMappings() throws {
    let now = Date()
    let remote = "git@github.com:Example/Project.git"
    let threads = [
        ThreadRecord(
            id: "one",
            device: "mini",
            title: "One",
            cwd: "/mini/project",
            createdAt: now,
            updatedAt: now,
            sourceFile: "/tmp/one",
            gitRepositoryURL: remote
        ),
        ThreadRecord(
            id: "two",
            device: "book",
            title: "Two",
            cwd: "/book/project",
            createdAt: now,
            updatedAt: now.addingTimeInterval(-1),
            sourceFile: "/tmp/two",
            gitRepositoryURL: remote,
            archived: true
        ),
        ThreadRecord(
            id: "mapped",
            device: "mini",
            title: "Mapped",
            cwd: "/old/location/subdir",
            createdAt: now,
            updatedAt: now.addingTimeInterval(-2),
            sourceFile: "/tmp/mapped"
        ),
    ]
    let mappings = [
        ProjectPathMapping(
            device: "mini",
            sourcePath: "/old/location",
            destinationPath: "/new/project"
        ),
    ]
    let groups = ThreadSearchService().groups(
        index: ThreadIndex(threads: threads),
        projectPathMappings: mappings
    )
    let canonical = groups.first { $0.projectIdentity == "github.com/Example/Project" }
    #expect(canonical?.devices == ["book", "mini"])
    #expect(canonical?.activeThreads == 1)
    #expect(canonical?.archivedThreads == 1)
    #expect(canonical?.threads.map(\.id) == ["one", "two"])
    #expect(groups.contains { $0.projectIdentity == "/new/project/subdir" })
}

@Test func threadSearchUsesSSHTransportPinsDeviceAndIsolatesOfflineDevice() throws {
    let root = try threadSearchTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let remoteRecord = ThreadRecord(
        id: "remote",
        device: "book",
        title: "Remote",
        cwd: "/Users/book/project",
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: "/Users/book/.codex/sessions/remote.jsonl"
    )
    let match = ThreadSearchMatch(
        threadID: "remote",
        device: "spoofed",
        title: "Remote",
        cwd: remoteRecord.cwd,
        projectIdentity: remoteRecord.cwd,
        archived: false,
        updatedAt: remoteRecord.updatedAt,
        score: 1,
        snippets: ["needle"]
    )
    let response = root.appendingPathComponent("response.json")
    let argumentsFile = root.appendingPathComponent("arguments.txt")
    try Serialization.encoder().encode([match]).write(to: response)
    let fakeSSH = root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        /usr/bin/printf '%s\n' "$*" > '\(argumentsFile.path)'
        /bin/cat >/dev/null
        /bin/cat '\(response.path)'
        """
    try Data((script + "\n").utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(name: "book", kind: .ssh, host: "book.example"),
            DeviceConfiguration(name: "offline", kind: .ssh, host: "offline.example"),
        ]
    )
    let service = ThreadSearchService(sshExecutable: fakeSSH.path)
    let report = try service.search(
        query: "needle",
        index: ThreadIndex(threads: [remoteRecord]),
        configuration: configuration,
        projectPathMappings: [],
        baseURL: root
    )
    #expect(report.matches.count == 1)
    #expect(report.matches[0].device == "book")
    #expect(report.issues.count == 1)
    #expect(report.issues[0].device == "offline")
    let arguments = try String(contentsOf: argumentsFile, encoding: .utf8)
    #expect(arguments.contains("search-files"))
    #expect(arguments.contains("--stdin"))
    #expect(arguments.contains("search-cache.json"))
}

private func threadSearchTemporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}
