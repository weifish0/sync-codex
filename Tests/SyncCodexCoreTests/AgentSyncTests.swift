import Foundation
import Testing
@testable import SyncCodexCore

@Test func agentStoreCreatesBackupBeforeWrite() throws {
    let home = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: home) }
    let agents = home.appendingPathComponent("AGENTS.md")
    try Data("old\n".utf8).write(to: agents)

    let result = try AgentFileStore().write("new\n", codexHome: home)

    #expect(try String(contentsOf: agents, encoding: .utf8) == "new\n")
    #expect(result.backupPath != nil)
    #expect(try String(contentsOfFile: result.backupPath!, encoding: .utf8) == "old\n")
    let attributes = try FileManager.default.attributesOfItem(atPath: result.backupPath!)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func firstAgentSyncRequiresForceWhenFilesDiffer() throws {
    let fixture = try SyncFixture(source: "source\n", target: "target\n")
    defer { fixture.remove() }

    #expect(throws: AgentFileError.self) {
        try fixture.service.sync(
            from: "mini",
            to: "book",
            force: false,
            configuration: fixture.configuration,
            baseURL: fixture.root
        )
    }

    let result = try fixture.service.sync(
        from: "mini",
        to: "book",
        force: true,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    #expect(result.kind == .forced)
    #expect(try fixture.contents(device: "book") == "source\n")
}

@Test func concurrentNonOverlappingAgentChangesAreMergedToBothDevices() throws {
    let fixture = try SyncFixture(source: "# Rules\n\n- shared\n", target: "# Rules\n\n- shared\n")
    defer { fixture.remove() }

    _ = try fixture.service.sync(
        from: "mini",
        to: "book",
        force: false,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    try fixture.write("# Mini Rules\n\n# Rules\n\n- shared\n", device: "mini")
    try fixture.write("# Rules\n\n- shared\n\n# Book Rules\n", device: "book")

    let result = try fixture.service.sync(
        from: "mini",
        to: "book",
        force: false,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )

    #expect(result.kind == .merged)
    #expect(try fixture.contents(device: "mini") == fixture.contents(device: "book"))
    #expect(try fixture.contents(device: "mini").contains("# Mini Rules"))
    #expect(try fixture.contents(device: "mini").contains("# Book Rules"))
}

private final class SyncFixture {
    let root: URL
    let mini: URL
    let book: URL
    let configuration: SyncCodexConfiguration
    let service = AgentSyncService()

    init(source: String, target: String) throws {
        root = try temporaryDirectory()
        mini = root.appendingPathComponent("mini", isDirectory: true)
        book = root.appendingPathComponent("book", isDirectory: true)
        try FileManager.default.createDirectory(at: mini, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: book, withIntermediateDirectories: true)
        try Data(source.utf8).write(to: mini.appendingPathComponent("AGENTS.md"))
        try Data(target.utf8).write(to: book.appendingPathComponent("AGENTS.md"))
        configuration = SyncCodexConfiguration(
            stateDirectory: ".state",
            devices: [
                DeviceConfiguration(name: "mini", kind: .local, codexHome: mini.path),
                DeviceConfiguration(name: "book", kind: .local, codexHome: book.path),
            ]
        )
    }

    func write(_ content: String, device: String) throws {
        let home = device == "mini" ? mini : book
        try Data(content.utf8).write(to: home.appendingPathComponent("AGENTS.md"), options: .atomic)
    }

    func contents(device: String) throws -> String {
        let home = device == "mini" ? mini : book
        return try String(contentsOf: home.appendingPathComponent("AGENTS.md"), encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
