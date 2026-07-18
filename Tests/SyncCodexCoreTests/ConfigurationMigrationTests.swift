import Foundation
import Testing
@testable import SyncCodexCore

@Test func configurationUpgradePlansBacksUpAndMigratesSchemaOne() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = root.appendingPathComponent("config.json")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let legacy = SyncCodexConfiguration(
        schemaVersion: 1,
        stateDirectory: ".sync-codex",
        devices: [
            DeviceConfiguration(name: "mini", kind: .local),
            DeviceConfiguration(name: "book", kind: .ssh, host: "book.example"),
        ]
    )
    let original = try Serialization.encoder().encode(legacy)
    try original.write(to: file)

    let service = ConfigurationMigrationService()
    let plan = try service.plan(configurationURL: file)
    #expect(plan.fromSchemaVersion == 1)
    #expect(plan.toSchemaVersion == ConfigurationStore.currentSchemaVersion)
    #expect(plan.upgradeRequired)
    #expect(plan.requiresConfirmation)
    #expect(plan.backupPath != nil)
    #expect(try Data(contentsOf: file) == original)
    #expect(throws: ConfigurationUpgradeError.self) {
        try service.apply(plan, configurationURL: file, confirmed: false)
    }
    #expect(try Data(contentsOf: file) == original)

    let migrated = try service.apply(plan, configurationURL: file, confirmed: true)
    #expect(migrated.schemaVersion == ConfigurationStore.currentSchemaVersion)
    #expect(migrated.devices == legacy.devices)
    let backup = URL(fileURLWithPath: plan.backupPath!)
    #expect(try Data(contentsOf: backup) == original)
    let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let currentPlan = try service.plan(configurationURL: file)
    #expect(!currentPlan.upgradeRequired)
    #expect(currentPlan.backupPath == nil)
}

@Test func configurationUpgradeRejectsStalePlanFutureSchemaAndDuplicateDevices() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = root.appendingPathComponent("config.json")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let legacy = SyncCodexConfiguration(
        schemaVersion: 1,
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )
    try Serialization.encoder().encode(legacy).write(to: file)
    let service = ConfigurationMigrationService()
    let plan = try service.plan(configurationURL: file)
    var changed = legacy
    changed.stateDirectory = ".different-state"
    try Serialization.encoder().encode(changed).write(to: file)
    #expect(throws: ConfigurationUpgradeError.self) {
        try service.apply(plan, configurationURL: file, confirmed: true)
    }

    let future = SyncCodexConfiguration(
        schemaVersion: ConfigurationStore.currentSchemaVersion + 1,
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )
    try Serialization.encoder().encode(future).write(to: file)
    #expect(throws: ConfigurationError.self) {
        try service.plan(configurationURL: file)
    }

    let duplicate = SyncCodexConfiguration(devices: [
        DeviceConfiguration(name: "same", kind: .local),
        DeviceConfiguration(name: "same", kind: .local),
    ])
    #expect(throws: ConfigurationError.self) {
        try ConfigurationStore().write(duplicate, to: file)
    }
}
