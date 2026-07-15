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
    {"timestamp":"2026-07-15T10:00:00Z","type":"session_meta","payload":{"id":"thread-1","timestamp":"2026-07-15T10:00:00Z","cwd":"/tmp/project","cli_version":"0.144.2","source":"cli","git":{"branch":"main"}}}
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
