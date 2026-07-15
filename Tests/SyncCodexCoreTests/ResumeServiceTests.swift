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

    let plan = try ResumeService().plan(
        threadID: thread.id,
        prompt: nil,
        index: ThreadIndex(threads: [thread]),
        configuration: configuration,
        baseURL: FileManager.default.temporaryDirectory
    )

    #expect(plan.executable == "/usr/bin/ssh")
    #expect(plan.arguments.contains("-t"))
    #expect(plan.arguments.contains("test@book.local"))
    #expect(plan.arguments.last?.contains("codex") == true)
    #expect(plan.arguments.last?.contains("thread-1") == true)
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

