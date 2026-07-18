import Foundation
import Testing
@testable import SyncCodexCore

@Test func hubStateLockRejectsContentionReleasesAndUsesPrivatePermissions() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )
    let first = HubStateLock()
    let second = HubStateLock()
    _ = try first.withLock(
        configuration: configuration,
        baseURL: root,
        operation: "first"
    ) {
        #expect(throws: HubStateLockError.self) {
            try second.withLock(
                configuration: configuration,
                baseURL: root,
                operation: "second"
            ) {}
        }
    }
    var acquiredAfterRelease = false
    try second.withLock(
        configuration: configuration,
        baseURL: root,
        operation: "after release"
    ) {
        acquiredAfterRelease = true
    }
    #expect(acquiredAfterRelease)
    let lockFile = root.appendingPathComponent("state/hub.lock")
    let attributes = try FileManager.default.attributesOfItem(atPath: lockFile.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}
