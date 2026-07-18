import Foundation
import Testing
@testable import SyncCodexCore

@Test func localResumePlanUsesThreadDirectory() throws {
    let cwd = FileManager.default.temporaryDirectory
    let thread = testThread(device: "mini", cwd: cwd.path)
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local, codexExecutable: "/opt/codex"),
    ])

    let plan = try ResumeService().plan(
        threadID: thread.id,
        prompt: "continue",
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        baseURL: cwd
    )

    #expect(plan.executable == "/opt/codex")
    #expect(plan.arguments == ["resume", "thread-1", "continue"])
    #expect(plan.currentDirectory == cwd)
}

@Test func remoteResumePlanUsesInteractiveSSH() throws {
    let thread = testThread(device: "book", cwd: "/Users/test/Project With Space")
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "book", kind: .ssh, host: "test@book.local"),
    ])
    let mappings = [
        ProjectPathMapping(
            device: "book",
            sourcePath: "/Users/test/Project With Space",
            destinationPath: "/Volumes/Work/Renamed Project"
        ),
    ]

    let plan = try ResumeService().plan(
        threadID: thread.id,
        prompt: nil,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        baseURL: FileManager.default.temporaryDirectory,
        projectPathMappings: mappings
    )

    #expect(plan.executable == "/usr/bin/ssh")
    #expect(plan.arguments.contains("-t"))
    #expect(plan.arguments.contains("test@book.local"))
    #expect(plan.arguments.last?.contains("codex") == true)
    #expect(plan.arguments.last?.contains("thread-1") == true)
    #expect(plan.arguments.last?.contains("/Volumes/Work/Renamed Project") == true)
    #expect(plan.arguments.last?.contains("/Users/test/Project With Space") == false)
}

@Test func localResumePlanUsesRelocatedProjectDirectory() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let destination = root.appendingPathComponent("Renamed Project", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let thread = testThread(device: "mini", cwd: "/missing/Original Project")
    let configuration = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "mini", kind: .local),
    ])
    let mappings = [
        ProjectPathMapping(
            device: "mini",
            sourcePath: "/missing/Original Project",
            destinationPath: destination.path
        ),
    ]

    let plan = try ResumeService().plan(
        threadID: thread.id,
        prompt: nil,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        baseURL: root,
        projectPathMappings: mappings
    )

    #expect(plan.currentDirectory == destination)
    #expect(plan.displayCommand.contains(destination.path))
}

private func testThread(device: String, cwd: String) -> ThreadRecord {
    ThreadRecord(
        id: "thread-1",
        device: device,
        title: "Test",
        cwd: cwd,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2),
        sourceFile: "/tmp/session.jsonl"
    )
}
