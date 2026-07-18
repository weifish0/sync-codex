import Foundation
import Testing
@testable import SyncCodexCore

@Test func scannerReadsMetadataAndFirstUserMessage() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sessions = root.appendingPathComponent("sessions/2026/07/15", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let file = sessions.appendingPathComponent("rollout-test.jsonl")
    let contents = """
    {"timestamp":"2026-07-15T10:00:00Z","type":"session_meta","payload":{"id":"thread-1","timestamp":"2026-07-15T10:00:00Z","cwd":"/tmp/project","cli_version":"0.144.2","source":"cli","git":{"branch":"main","commit_hash":"0123456789012345678901234567890123456789","repository_url":"git@github.com:example/project.git"}}}
    {"timestamp":"2026-07-15T10:01:00Z","type":"event_msg","payload":{"type":"user_message","message":"Build   a cross-device\\nthread index"}}

    """
    try Data(contents.utf8).write(to: file)

    let records = try SessionScanner().scan(codexHome: root, device: "mini")

    #expect(records.count == 1)
    #expect(records[0].id == "thread-1")
    #expect(records[0].device == "mini")
    #expect(records[0].title == "Build a cross-device thread index")
    #expect(records[0].cwd == "/tmp/project")
    #expect(records[0].gitBranch == "main")
    #expect(records[0].gitCommit == "0123456789012345678901234567890123456789")
    #expect(records[0].gitRepositoryURL == "git@github.com:example/project.git")
    #expect(records[0].codexVersion == "0.144.2")
}

@Test func configurationRoundTrips() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = root.appendingPathComponent("config.json")
    defer { try? FileManager.default.removeItem(at: root) }

    let expected = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
        DeviceConfiguration(name: "book", kind: .ssh, host: "book.local"),
    ])
    try ConfigurationStore().write(expected, to: file)

    #expect(try ConfigurationStore().load(from: file) == expected)
}

@Test func threadIndexRefreshUsesReplaceableSSHTransportAndPinsConfiguredDevice() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let response = root.appendingPathComponent("threads.json")
    let argumentsFile = root.appendingPathComponent("ssh-arguments.txt")
    let record = ThreadRecord(
        id: "remote-thread",
        device: "spoofed-device",
        title: "Remote work",
        cwd: "/Users/book/Developer/project",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2),
        sourceFile: "/Users/book/.codex/sessions/rollout.jsonl"
    )
    try Serialization.encoder().encode([record]).write(to: response)
    let fakeSSH = root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        /usr/bin/printf '%s\n' "$*" > '\(argumentsFile.path)'
        /bin/cat '\(response.path)'
        """
    try Data((script + "\n").utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(
                name: "book",
                kind: .ssh,
                host: "book.example",
                codexHome: "/Users/book/Codex Home",
                executable: "/Users/book/bin/sync-codex"
            ),
        ]
    )
    let store = ThreadIndexStore(sshExecutable: fakeSSH.path)
    let index = try store.refresh(configuration: configuration, baseURL: root)
    #expect(index.threads.count == 1)
    #expect(index.threads[0].id == record.id)
    #expect(index.threads[0].device == "book")
    let arguments = try String(contentsOf: argumentsFile, encoding: .utf8)
    #expect(arguments.contains("-o BatchMode=yes book.example"))
    #expect(arguments.contains("scan"))
    #expect(arguments.contains("/Users/book/Codex Home"))
    #expect(arguments.contains(".sync-codex/scan-cache.json"))
    let saved = try store.load(configuration: configuration, baseURL: root)
    #expect(saved.threads == index.threads)
}

@Test func incrementalScannerReusesUnchangedFilesTracksArchivesAndDropsRemovedFiles() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let sessions = root.appendingPathComponent("sessions/2026/07/18", isDirectory: true)
    let archived = root.appendingPathComponent("archived_sessions", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
    let activeFile = sessions.appendingPathComponent("active.jsonl")
    let archivedFile = archived.appendingPathComponent("archived.jsonl")
    let active = """
        {"type":"session_meta","payload":{"id":"active","timestamp":"2026-07-18T00:00:00Z","cwd":"/tmp/active"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Active thread"}}

        """
    let old = """
        {"type":"session_meta","payload":{"id":"archived","timestamp":"2026-07-17T00:00:00Z","cwd":"/tmp/old"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Archived thread"}}

        """
    try Data(active.utf8).write(to: activeFile)
    try Data(old.utf8).write(to: archivedFile)
    let cache = root.appendingPathComponent("state/cache.json")
    let scanner = SessionScanner()

    let first = try scanner.scanIncremental(codexHome: root, device: "mini", cacheURL: cache)
    #expect(first.parsedFiles == 2)
    #expect(first.reusedFiles == 0)
    #expect(first.removedFiles == 0)
    #expect(first.records.first(where: { $0.id == "active" })?.isArchived == false)
    #expect(first.records.first(where: { $0.id == "archived" })?.isArchived == true)

    let second = try scanner.scanIncremental(codexHome: root, device: "mini", cacheURL: cache)
    #expect(second.parsedFiles == 0)
    #expect(second.reusedFiles == 2)
    let handle = try FileHandle(forWritingTo: activeFile)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{\"type\":\"event_msg\",\"payload\":{}}\n".utf8))
    try handle.close()
    let third = try scanner.scanIncremental(codexHome: root, device: "mini", cacheURL: cache)
    #expect(third.parsedFiles == 1)
    #expect(third.reusedFiles == 1)

    try FileManager.default.removeItem(at: archivedFile)
    let fourth = try scanner.scanIncremental(codexHome: root, device: "mini", cacheURL: cache)
    #expect(fourth.records.map(\.id) == ["active"])
    #expect(fourth.parsedFiles == 0)
    #expect(fourth.reusedFiles == 1)
    #expect(fourth.removedFiles == 1)
    let attributes = try FileManager.default.attributesOfItem(atPath: cache.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func indexRefreshTimesOutOfflineDeviceAndPreservesItsPreviousThreads() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let localHome = root.appendingPathComponent("local-codex", isDirectory: true)
    let sessions = localHome.appendingPathComponent("sessions/2026/07/18", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let localFile = sessions.appendingPathComponent("local.jsonl")
    try Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"local\",\"cwd\":\"/tmp\"}}\n".utf8)
        .write(to: localFile)
    let fakeSSH = root.appendingPathComponent("slow-ssh")
    try Data("#!/bin/sh\nexec /bin/sleep 2\n".utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(name: "mini", kind: .local, codexHome: localHome.path),
            DeviceConfiguration(name: "book", kind: .ssh, host: "offline.example"),
        ]
    )
    let previousRemote = ThreadRecord(
        id: "remote-old",
        device: "book",
        title: "Preserved",
        cwd: "/Users/book/project",
        createdAt: Date(),
        updatedAt: Date(),
        sourceFile: "/Users/book/.codex/sessions/old.jsonl"
    )
    let store = ThreadIndexStore(sshExecutable: fakeSSH.path)
    try store.save(
        ThreadIndex(threads: [previousRemote]),
        configuration: configuration,
        baseURL: root
    )
    let started = Date()
    let report = try store.refreshReport(
        configuration: configuration,
        baseURL: root,
        timeout: 0.05
    )
    #expect(Date().timeIntervalSince(started) < 1)
    #expect(report.refreshedDevices == ["mini"])
    #expect(report.issues.count == 1)
    #expect(report.issues[0].device == "book")
    #expect(report.issues[0].message.contains("timed out"))
    #expect(report.issues[0].preservedThreads == 1)
    #expect(Set(report.index.threads.map(\.id)) == Set(["local", "remote-old"]))
}
