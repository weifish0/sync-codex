import Foundation
import Testing
@testable import SyncCodexCore

@Test func capabilityPairingStoresOnlyHashExpiresAndRevokesStaleSafely() throws {
    let fixture = try PairingFixture()
    defer { fixture.remove() }
    let rawToken = "scx_abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
    let service = PairingService(tokenGenerator: { rawToken })
    let plan = try service.createPlan(
        label: "Wei's iPhone",
        timeToLive: 3600,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    #expect(throws: PairingError.self) {
        try service.applyCreate(
            plan,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            confirmed: false
        )
    }
    let credential = try service.applyCreate(
        plan,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true,
        now: Date(timeIntervalSince1970: 100)
    )
    #expect(credential.token == rawToken)
    #expect(credential.summary.scopes == [PairingService.dashboardReadScope])
    let stateURL = service.stateURL(configuration: fixture.configuration, baseURL: fixture.root)
    let stateData = try Data(contentsOf: stateURL)
    #expect(!String(decoding: stateData, as: UTF8.self).contains(rawToken))
    let attributes = try FileManager.default.attributesOfItem(atPath: stateURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try service.validate(
        token: rawToken,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        now: Date(timeIntervalSince1970: 200)
    )
    #expect(throws: PairingError.self) {
        try service.validate(
            token: rawToken,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            now: Date(timeIntervalSince1970: 4_000)
        )
    }

    let revoke = try service.revokePlan(
        id: credential.summary.id,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    let secondPlan = try service.createPlan(
        label: "Another client",
        timeToLive: 3600,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    let secondService = PairingService(tokenGenerator: {
        "scx_ZYXWVUTSRQPONMLKJIHGFEDCBA9876543210zyxwvut"
    })
    _ = try secondService.applyCreate(
        secondPlan,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true,
        now: Date(timeIntervalSince1970: 300)
    )
    #expect(throws: PairingError.self) {
        try service.applyRevoke(
            revoke,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            confirmed: true
        )
    }
    let currentRevoke = try service.revokePlan(
        id: credential.summary.id,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    _ = try service.applyRevoke(
        currentRevoke,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true,
        now: Date(timeIntervalSince1970: 400)
    )
    #expect(throws: PairingError.self) {
        try service.validate(
            token: rawToken,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            now: Date(timeIntervalSince1970: 500)
        )
    }
}

@Test func tailscaleStatusAndServeAreDiscoveredDryRunConfirmedAndStaleSafe() throws {
    let fixture = try PairingFixture()
    defer { fixture.remove() }
    let executable = fixture.root.appendingPathComponent("tailscale")
    let marker = fixture.root.appendingPathComponent("served")
    let arguments = fixture.root.appendingPathComponent("arguments.txt")
    let script = """
        #!/bin/sh
        if [ "$1" = 'status' ]; then
          /usr/bin/printf '%s' '{"Version":"1.92.1","BackendState":"Running","Self":{"Online":true,"DNSName":"mini.tailnet.ts.net.","TailscaleIPs":["100.64.0.1"]},"Peer":{"peer":{"Online":true}}}'
          exit 0
        fi
        if [ "$1" = 'serve' ] && [ "$2" = 'status' ]; then
          if [ -f '\(marker.path)' ]; then
            /usr/bin/printf '%s' '{"Web":{"https:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8420"}}}}}'
          else
            /usr/bin/printf '%s' '{}'
          fi
          exit 0
        fi
        /usr/bin/printf '%s\n' "$@" > '\(arguments.path)'
        /usr/bin/touch '\(marker.path)'
        """
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let service = TailscaleService()
    let status = try service.status(executable: executable.path)
    #expect(status.online)
    #expect(status.peerCount == 1)
    #expect(status.dashboardURL == "https://mini.tailnet.ts.net")
    let plan = try service.servePlan(executable: executable.path, port: 8420)
    #expect(plan.action == .configure)
    #expect(throws: TailscaleError.self) {
        try service.applyServe(plan, confirmed: false)
    }
    let applied = try service.applyServe(plan, confirmed: true)
    #expect(applied.tailnetURL == "https://mini.tailnet.ts.net")
    #expect(try String(contentsOf: arguments, encoding: .utf8).contains("--bg\n8420"))
    #expect(try service.servePlan(executable: executable.path, port: 8420).action == .noChanges)

    try FileManager.default.removeItem(at: marker)
    let stale = try service.servePlan(executable: executable.path, port: 8420)
    try Data("changed".utf8).write(to: marker)
    #expect(throws: TailscaleError.self) {
        try service.applyServe(stale, confirmed: true)
    }
}

@Test func tailscaleDashboardAPIRequiresScopedCapabilityButLoopbackStaysAvailable() throws {
    let fixture = try PairingFixture()
    defer { fixture.remove() }
    let rawToken = "scx_abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
    let pairing = PairingService(tokenGenerator: { rawToken })
    let plan = try pairing.createPlan(
        label: "iPhone",
        timeToLive: 3600,
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    _ = try pairing.applyCreate(
        plan,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    try ThreadIndexStore().save(
        ThreadIndex(generatedAt: Date(), threads: []),
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    let application = try DashboardHTTPApplication(
        configuration: fixture.configuration,
        baseURL: fixture.root,
        assets: DashboardAssets(html: Data(), css: Data(), javaScript: Data())
    )
    let local = application.respond(to: DashboardHTTPRequest(method: "GET", target: "/api/snapshot"))
    #expect(local.status == 200)
    let unpaired = application.respond(to: DashboardHTTPRequest(
        method: "GET",
        target: "/api/snapshot",
        headers: ["Tailscale-User-Login": "wei@example.test"]
    ))
    #expect(unpaired.status == 401)
    #expect(unpaired.headers["WWW-Authenticate"] != nil)
    let paired = application.respond(to: DashboardHTTPRequest(
        method: "GET",
        target: "/api/snapshot",
        headers: [
            "Tailscale-User-Login": "wei@example.test",
            "Authorization": "Bearer \(rawToken)",
        ]
    ))
    #expect(paired.status == 200)
}

private struct PairingFixture {
    let root: URL
    let configuration: SyncCodexConfiguration

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        configuration = SyncCodexConfiguration(
            stateDirectory: root.appendingPathComponent("state").path,
            devices: [DeviceConfiguration(name: "mini", kind: .local, codexHome: root.path)]
        )
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
