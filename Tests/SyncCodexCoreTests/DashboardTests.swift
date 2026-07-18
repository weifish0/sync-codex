import Foundation
import Testing
@testable import SyncCodexCore

@Test func dashboardSnapshotUsesIndexedStateWithoutReadingRolloutContent() throws {
    let fixture = try DashboardFixture()
    defer { fixture.remove() }
    let older = Date(timeIntervalSince1970: 100)
    let newer = Date(timeIntervalSince1970: 200)
    try fixture.saveIndex([
        ThreadRecord(
            id: "older",
            device: "mini",
            title: "Older thread",
            cwd: "/old/project",
            createdAt: older,
            updatedAt: older,
            sourceFile: "/private/rollouts/older.jsonl",
            archived: true
        ),
        ThreadRecord(
            id: "newer",
            device: "mini",
            title: "Continue TODO implementation",
            cwd: "/new/project",
            createdAt: newer,
            updatedAt: newer,
            sourceFile: "/private/rollouts/newer.jsonl"
        ),
    ], generatedAt: newer)
    try ProjectPathMappingStore().save(
        ProjectPathMappingState(mappings: [
            ProjectPathMapping(
                device: "mini",
                sourcePath: "/new/project",
                destinationPath: "/moved/project"
            ),
        ]),
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    try ProjectHandoffRecordStore().save(
        fixture.handoff(createdAt: newer),
        configuration: fixture.configuration,
        baseURL: fixture.root
    )

    let snapshot = try DashboardService().snapshot(
        configuration: fixture.configuration,
        baseURL: fixture.root,
        now: Date(timeIntervalSince1970: 300)
    )
    #expect(snapshot.healthy)
    #expect(snapshot.indexedThreads == 2)
    #expect(snapshot.devices == [
        DashboardDevice(name: "mini", kind: .local, state: "Indexed", indexedThreads: 2),
    ])
    #expect(snapshot.recentThreads.map(\.id) == ["newer", "older"])
    #expect(snapshot.recentThreads[0].workingDirectory == "/moved/project")
    #expect(snapshot.projects.contains { $0.id == "/moved/project" })
    #expect(snapshot.recentHandoffs.map(\.id) == ["handoff"])
    let encoded = String(
        data: try Serialization.encoder().encode(snapshot),
        encoding: .utf8
    )!
    #expect(!encoded.contains("sourceFile"))
    #expect(!encoded.contains("rollouts"))
}

@Test func dashboardHTTPApplicationServesOnlyKnownReadOnlyRoutesWithSecurityHeaders() throws {
    let fixture = try DashboardFixture()
    defer { fixture.remove() }
    try fixture.saveIndex([], generatedAt: Date(timeIntervalSince1970: 100))
    let application = try DashboardHTTPApplication(
        configuration: fixture.configuration,
        baseURL: fixture.root,
        assets: DashboardAssets(
            html: Data("dashboard html".utf8),
            css: Data("dashboard css".utf8),
            javaScript: Data("dashboard js".utf8)
        )
    )

    let page = application.respond(to: DashboardHTTPRequest(method: "GET", target: "/"))
    #expect(page.status == 200)
    #expect(String(data: page.body, encoding: .utf8) == "dashboard html")
    #expect(page.headers["Cache-Control"] == "no-store")
    #expect(page.headers["Content-Security-Policy"]?.contains("default-src 'self'") == true)
    #expect(page.headers["X-Frame-Options"] == "DENY")

    let snapshot = application.respond(
        to: DashboardHTTPRequest(method: "GET", target: "/api/snapshot")
    )
    #expect(snapshot.status == 200)
    #expect(try Serialization.decoder().decode(DashboardSnapshot.self, from: snapshot.body).healthy)

    let missingQuery = application.respond(
        to: DashboardHTTPRequest(method: "GET", target: "/api/search?q=%20")
    )
    #expect(missingQuery.status == 400)
    let writeAttempt = application.respond(
        to: DashboardHTTPRequest(method: "POST", target: "/api/snapshot")
    )
    #expect(writeAttempt.status == 405)
    #expect(writeAttempt.headers["Allow"] == "GET")
    let unknown = application.respond(
        to: DashboardHTTPRequest(method: "GET", target: "/../../etc/passwd")
    )
    #expect(unknown.status == 404)
}

private struct DashboardFixture {
    let root: URL
    let configuration: SyncCodexConfiguration

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        configuration = SyncCodexConfiguration(
            stateDirectory: root.appendingPathComponent("state").path,
            devices: [
                DeviceConfiguration(
                    name: "mini",
                    kind: .local,
                    codexHome: root.appendingPathComponent("codex").path
                ),
            ]
        )
    }

    func saveIndex(_ threads: [ThreadRecord], generatedAt: Date) throws {
        try ThreadIndexStore().save(
            ThreadIndex(generatedAt: generatedAt, threads: threads),
            configuration: configuration,
            baseURL: root
        )
    }

    func handoff(createdAt: Date) -> ProjectHandoffRecord {
        ProjectHandoffRecord(
            handoffID: "handoff",
            status: .forked,
            sourceThreadID: "source",
            destinationThreadID: "destination",
            sourceDevice: "mini",
            targetDevice: "laptop",
            projectIdentity: "example.com/team/project",
            sourceBranch: "main",
            sourceHead: "abc",
            sourceUpstreamHead: "def",
            targetOriginalHead: "def",
            targetRepositoryPath: "/tmp/project",
            handoffRef: "refs/sync-codex/handoff",
            handoffBranch: "handoff/thread",
            bundleSHA256: "sha",
            bundleBytes: 10,
            createdAt: createdAt,
            completedAt: createdAt
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
