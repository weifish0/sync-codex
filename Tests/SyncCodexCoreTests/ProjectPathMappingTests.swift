import Foundation
import Testing
@testable import SyncCodexCore

@Test func projectPathMappingPersistsAndResolvesDescendants() throws {
    let root = try projectMappingTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: ".state",
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )
    let store = ProjectPathMappingStore()

    let mapping = try store.set(
        device: "mini",
        sourcePath: "/Users/test/Old Project",
        destinationPath: "/Volumes/Work/New Project",
        configuration: configuration,
        baseURL: root,
        updatedAt: Date(timeIntervalSince1970: 1)
    )
    let state = try store.load(configuration: configuration, baseURL: root)
    let resolved = try ProjectPathMappingStore.resolve(
        path: "/Users/test/Old Project/Sources/App",
        device: "mini",
        mappings: state.mappings
    )

    #expect(state.mappings == [mapping])
    #expect(resolved == "/Volumes/Work/New Project/Sources/App")
    let attributes = try FileManager.default.attributesOfItem(
        atPath: store.stateURL(configuration: configuration, baseURL: root).path
    )
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func projectPathMappingUsesMostSpecificSource() throws {
    let mappings = [
        ProjectPathMapping(device: "mini", sourcePath: "/old", destinationPath: "/new"),
        ProjectPathMapping(device: "mini", sourcePath: "/old/nested", destinationPath: "/special"),
    ]

    let resolved = try ProjectPathMappingStore.resolve(
        path: "/old/nested/project",
        device: "mini",
        mappings: mappings
    )

    #expect(resolved == "/special/project")
}

@Test func projectPathMappingSupportsRepeatedMoves() throws {
    let mappings = [
        ProjectPathMapping(device: "mini", sourcePath: "/first", destinationPath: "/second"),
        ProjectPathMapping(device: "mini", sourcePath: "/second", destinationPath: "/third"),
    ]

    let resolved = try ProjectPathMappingStore.resolve(
        path: "/first/Sources",
        device: "mini",
        mappings: mappings
    )

    #expect(resolved == "/third/Sources")
}

@Test func projectPathMappingsAreScopedToEachDevice() throws {
    let root = try projectMappingTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: ".state",
        devices: [
            DeviceConfiguration(name: "mini", kind: .local),
            DeviceConfiguration(name: "book", kind: .ssh, host: "book.local"),
        ]
    )
    let store = ProjectPathMappingStore()
    _ = try store.set(
        device: "mini",
        sourcePath: "/work/project",
        destinationPath: "/Users/mini/project",
        configuration: configuration,
        baseURL: root
    )
    _ = try store.set(
        device: "book",
        sourcePath: "/work/project",
        destinationPath: "/Users/book/project",
        configuration: configuration,
        baseURL: root
    )

    var mappings = try store.load(configuration: configuration, baseURL: root).mappings
    #expect(try ProjectPathMappingStore.resolve(
        path: "/work/project/Sources",
        device: "mini",
        mappings: mappings
    ) == "/Users/mini/project/Sources")
    #expect(try ProjectPathMappingStore.resolve(
        path: "/work/project/Sources",
        device: "book",
        mappings: mappings
    ) == "/Users/book/project/Sources")

    try store.remove(
        device: "mini",
        sourcePath: "/work/project",
        configuration: configuration,
        baseURL: root
    )
    mappings = try store.load(configuration: configuration, baseURL: root).mappings
    #expect(mappings.count == 1)
    #expect(mappings.first?.device == "book")
}

@Test func projectPathMappingRejectsCycles() throws {
    let root = try projectMappingTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: ".state",
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )
    let store = ProjectPathMappingStore()
    _ = try store.set(
        device: "mini",
        sourcePath: "/first",
        destinationPath: "/second",
        configuration: configuration,
        baseURL: root
    )

    #expect(throws: ProjectPathMappingError.self) {
        try store.set(
            device: "mini",
            sourcePath: "/second",
            destinationPath: "/first",
            configuration: configuration,
            baseURL: root
        )
    }
}

@Test func projectPathMappingRejectsFilesystemRootAsSource() throws {
    let root = try projectMappingTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: ".state",
        devices: [DeviceConfiguration(name: "mini", kind: .local)]
    )

    #expect(throws: ProjectPathMappingError.self) {
        try ProjectPathMappingStore().set(
            device: "mini",
            sourcePath: "/",
            destinationPath: "/new-root",
            configuration: configuration,
            baseURL: root
        )
    }
}

@Test func projectPathMappingCanRelocateIntoFilesystemRoot() throws {
    let mappings = [
        ProjectPathMapping(device: "mini", sourcePath: "/old", destinationPath: "/"),
    ]

    let resolved = try ProjectPathMappingStore.resolve(
        path: "/old/Users/test/project",
        device: "mini",
        mappings: mappings
    )

    #expect(resolved == "/Users/test/project")
}

private func projectMappingTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
