import Foundation
import Testing
@testable import SyncCodexCore

@Test func daemonRunOnceRefreshesIndexAndWritesPrivateStatus() throws {
    let root = try daemonTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let codexHome = root.appendingPathComponent("codex", isDirectory: true)
    let sessions = codexHome.appendingPathComponent("sessions/2026/07/18", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"thread\",\"cwd\":\"/tmp/project\"}}\n".utf8)
        .write(to: sessions.appendingPathComponent("thread.jsonl"))
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [DeviceConfiguration(name: "mini", kind: .local, codexHome: codexHome.path)]
    )
    let service = DaemonService()
    let status = try service.runOnce(
        configuration: configuration,
        baseURL: root,
        timeout: 1,
        interval: 300,
        startedAt: Date(timeIntervalSince1970: 1),
        cycle: 7
    )
    #expect(status.cycle == 7)
    #expect(status.indexedThreads == 1)
    #expect(status.refreshedDevices == ["mini"])
    #expect(status.issues.isEmpty)
    #expect(status.lastError == nil)
    #expect(status.nextCycleAt != nil)
    let stored = try service.loadStatus(configuration: configuration, baseURL: root)
    #expect(stored.cycle == status.cycle)
    #expect(stored.indexedThreads == status.indexedThreads)
    #expect(stored.refreshedDevices == status.refreshedDevices)
    #expect(stored.lastError == status.lastError)
    let statusURL = service.statusURL(configuration: configuration, baseURL: root)
    let attributes = try FileManager.default.attributesOfItem(atPath: statusURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func launchAgentInstallIsPlannedBackedUpValidatedAndUninstallIsRecoverable() throws {
    let root = try daemonTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("Home & User", isDirectory: true)
    let state = root.appendingPathComponent("State & Logs", isDirectory: true)
    let executable = root.appendingPathComponent("sync-codex")
    let configuration = root.appendingPathComponent("config.json")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    try Data("{}\n".utf8).write(to: configuration)
    let service = LaunchAgentService(
        launchctlExecutable: "/usr/bin/true",
        homeDirectory: home,
        userID: 501
    )
    let plan = try service.installPlan(
        executablePath: executable.path,
        configurationPath: configuration.path,
        interval: 120,
        timeout: 5,
        stateDirectory: state.path,
        baseURL: root
    )
    #expect(plan.action == .install)
    #expect(plan.requiresConfirmation)
    #expect(plan.plistContent?.contains("Home &amp; User") == false)
    #expect(plan.plistContent?.contains("State &amp; Logs") == true)
    #expect(throws: DaemonError.self) {
        try service.applyInstall(plan, confirmed: false, load: false)
    }
    #expect(!FileManager.default.fileExists(atPath: plan.plistPath))

    let installed = try service.applyInstall(plan, confirmed: true, load: false)
    #expect(installed.action == .install)
    #expect(!installed.loaded)
    #expect(FileManager.default.fileExists(atPath: plan.plistPath))
    let plistAttributes = try FileManager.default.attributesOfItem(atPath: plan.plistPath)
    #expect((plistAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    _ = try ProcessRunner().run(
        executable: "/usr/bin/plutil",
        arguments: ["-lint", plan.plistPath]
    )
    let noChanges = try service.installPlan(
        executablePath: executable.path,
        configurationPath: configuration.path,
        interval: 120,
        timeout: 5,
        stateDirectory: state.path,
        baseURL: root
    )
    #expect(noChanges.action == .noChanges)

    let changed = try service.installPlan(
        executablePath: executable.path,
        configurationPath: configuration.path,
        interval: 60,
        timeout: 5,
        stateDirectory: state.path,
        baseURL: root
    )
    let updated = try service.applyInstall(changed, confirmed: true, load: false)
    #expect(updated.backupPath != nil)
    #expect(FileManager.default.fileExists(atPath: updated.backupPath!))
    let uninstall = try service.uninstallPlan(stateDirectory: state.path, baseURL: root)
    #expect(throws: DaemonError.self) {
        try service.applyUninstall(uninstall, confirmed: false)
    }
    let removed = try service.applyUninstall(uninstall, confirmed: true)
    #expect(!FileManager.default.fileExists(atPath: removed.plistPath))
    #expect(FileManager.default.fileExists(atPath: removed.backupPath!))
}

private func daemonTemporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}
