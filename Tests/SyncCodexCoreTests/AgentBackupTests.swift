import Foundation
import Testing
@testable import SyncCodexCore

@Test func agentBackupRestoreIsDryRunStaleSafeAndBacksUpCurrentFile() throws {
    let root = try agentBackupTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let backupDirectory = root.appendingPathComponent(".sync-codex-backups", isDirectory: true)
    try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    let backup = backupDirectory.appendingPathComponent("AGENTS-20260718-000000-000-test.md")
    try Data("restored\n".utf8).write(to: backup)
    let current = root.appendingPathComponent("AGENTS.md")
    try Data("current\n".utf8).write(to: current)
    let store = AgentBackupStore()
    let plan = try store.restorePlan(backupName: backup.lastPathComponent, codexHome: root, device: "mini")
    #expect(plan.backup.sha256 == ContentHash.sha256("restored\n"))
    #expect(plan.currentSHA256 == ContentHash.sha256("current\n"))
    #expect(throws: AgentBackupError.self) {
        try store.restore(plan, codexHome: root, confirmed: false)
    }
    #expect(try String(contentsOf: current, encoding: .utf8) == "current\n")
    try Data("changed after plan\n".utf8).write(to: current)
    #expect(throws: AgentBackupError.self) {
        try store.restore(plan, codexHome: root, confirmed: true)
    }

    let currentPlan = try store.restorePlan(
        backupName: backup.lastPathComponent,
        codexHome: root,
        device: "mini"
    )
    let result = try store.restore(currentPlan, codexHome: root, confirmed: true)
    #expect(try String(contentsOf: current, encoding: .utf8) == "restored\n")
    #expect(result.write.backupPath != nil)
    #expect(try String(contentsOfFile: result.write.backupPath!, encoding: .utf8) == "changed after plan\n")
}

@Test func agentBackupPruneKeepsNewestAndRejectsChangedPlan() throws {
    let root = try agentBackupTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent(".sync-codex-backups", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for index in 1...3 {
        let file = directory.appendingPathComponent("AGENTS-20260718-00000\(index)-000-test.md")
        try Data("backup \(index)\n".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: TimeInterval(index))],
            ofItemAtPath: file.path
        )
    }
    let store = AgentBackupStore()
    let plan = try store.prunePlan(keep: 1, codexHome: root, device: "mini")
    #expect(plan.retained.map(\.name) == ["AGENTS-20260718-000003-000-test.md"])
    #expect(plan.deletions.count == 2)
    #expect(throws: AgentBackupError.self) {
        try store.prune(plan, codexHome: root, confirmed: false)
    }
    let extra = directory.appendingPathComponent("AGENTS-20260718-000004-000-test.md")
    try Data("extra\n".utf8).write(to: extra)
    #expect(throws: AgentBackupError.self) {
        try store.prune(plan, codexHome: root, confirmed: true)
    }
    let current = try store.prunePlan(keep: 1, codexHome: root, device: "mini")
    let result = try store.prune(current, codexHome: root, confirmed: true)
    #expect(result.deletedNames.count == 3)
    #expect(try store.list(codexHome: root, device: "mini").count == 1)
}

@Test func agentBackupServiceUsesSSHForRemoteListAndRestore() throws {
    let root = try agentBackupTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let backup = AgentBackup(
        device: "book",
        name: "AGENTS-20260718-000000-000-test.md",
        path: "/Users/book/.codex/.sync-codex-backups/AGENTS-test.md",
        size: 10,
        modifiedAt: Date(timeIntervalSince1970: 1),
        sha256: String(repeating: "a", count: 64)
    )
    let plan = AgentBackupRestorePlan(
        device: "book",
        backup: backup,
        destinationPath: "/Users/book/.codex/AGENTS.md",
        currentSHA256: String(repeating: "b", count: 64),
        currentExists: true
    )
    let result = AgentBackupRestoreResult(
        restored: backup,
        write: AgentWriteResult(path: plan.destinationPath, backupPath: "/Users/book/.codex/backup.md")
    )
    let listFile = root.appendingPathComponent("list.json")
    let planFile = root.appendingPathComponent("plan.json")
    let resultFile = root.appendingPathComponent("result.json")
    try Serialization.encoder().encode([backup]).write(to: listFile)
    try Serialization.encoder().encode(plan).write(to: planFile)
    try Serialization.encoder().encode(result).write(to: resultFile)
    let argumentsFile = root.appendingPathComponent("arguments.txt")
    let fakeSSH = root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        /usr/bin/printf '%s\n' "$*" >> '\(argumentsFile.path)'
        case "$*" in
          *restore-plan*) /bin/cat '\(planFile.path)' ;;
          *restore*) /bin/cat '\(resultFile.path)' ;;
          *list*) /bin/cat '\(listFile.path)' ;;
          *) exit 2 ;;
        esac
        """
    try Data((script + "\n").utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let device = DeviceConfiguration(name: "book", kind: .ssh, host: "book.example")
    let service = AgentBackupService(sshExecutable: fakeSSH.path)
    #expect(try service.list(device: device, baseURL: root) == [backup])
    #expect(try service.restorePlan(backupName: backup.name, device: device, baseURL: root) == plan)
    #expect(try service.restore(plan, device: device, baseURL: root, confirmed: true) == result)
    let arguments = try String(contentsOf: argumentsFile, encoding: .utf8)
    #expect(arguments.contains("backup-file"))
    #expect(arguments.contains("restore-plan"))
    #expect(arguments.contains("--plan"))
}

private func agentBackupTemporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}
