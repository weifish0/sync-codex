import Foundation
import Testing
@testable import SyncCodexCore

@Test func notificationConfigurationIsPrivateTokenSafeAndStaleChecked() throws {
    let fixture = try NotificationFixture()
    defer { fixture.remove() }
    let service = NotificationService()
    let secret = "tk_secret-value.123"
    try Data((secret + "\n").utf8).write(to: fixture.tokenURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.tokenURL.path)
    #expect(throws: NotificationError.self) {
        try service.configurationPlan(
            server: "https://ntfy.example.test",
            topic: "private_topic_123",
            tokenFile: fixture.tokenURL,
            automaticKinds: [.completed],
            configuration: fixture.configuration,
            baseURL: fixture.root
        )
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.tokenURL.path)

    let stale = try service.configurationPlan(
        server: "https://ntfy.example.test",
        topic: "private_topic_123",
        tokenFile: fixture.tokenURL,
        automaticKinds: [.error, .completed],
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    #expect(stale.requiresConfirmation)
    #expect(!String(decoding: try Serialization.encoder().encode(stale), as: UTF8.self).contains(secret))
    #expect(throws: NotificationError.self) {
        try service.applyConfiguration(
            stale,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            confirmed: false
        )
    }
    try Data("tk_changed-value.456\n".utf8).write(to: fixture.tokenURL)
    #expect(throws: NotificationError.self) {
        try service.applyConfiguration(
            stale,
            configuration: fixture.configuration,
            baseURL: fixture.root,
            confirmed: true
        )
    }

    let plan = try service.configurationPlan(
        server: "https://ntfy.example.test/",
        topic: "private_topic_123",
        tokenFile: fixture.tokenURL,
        automaticKinds: [.completed, .error],
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    let saved = try service.applyConfiguration(
        plan,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    #expect(saved.server == "https://ntfy.example.test/")
    #expect(saved.automaticKinds == [.completed, .error])
    let configURL = service.configurationURL(
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    let attributes = try FileManager.default.attributesOfItem(atPath: configURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(!String(decoding: try Data(contentsOf: configURL), as: UTF8.self).contains("tk_changed-value.456"))
}

@Test func automaticNotificationsOptInAndOutboxRecordsArePrivate() throws {
    let fixture = try NotificationFixture()
    defer { fixture.remove() }
    let service = NotificationService()
    let skipped = try service.emitAutomatic(
        kind: .completed,
        title: "Done",
        message: "Nothing should be queued without configuration.",
        source: "test",
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    #expect(skipped == nil)
    #expect(try service.list(configuration: fixture.configuration, baseURL: fixture.root).isEmpty)

    let record = try service.emit(
        kind: .approvalRequired,
        title: "Approval needed",
        message: "Review the dry-run plan.",
        source: "test",
        configuration: fixture.configuration,
        baseURL: fixture.root,
        automatic: false,
        now: Date(timeIntervalSince1970: 10)
    )
    #expect(record.status == .pending)
    #expect(record.attempts == 0)
    let records = try service.list(configuration: fixture.configuration, baseURL: fixture.root)
    #expect(records == [record])
    let recordURL = service.recordsDirectory(
        configuration: fixture.configuration,
        baseURL: fixture.root
    ).appendingPathComponent("\(record.id).json")
    let attributes = try FileManager.default.attributesOfItem(atPath: recordURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func ntfyDeliveryKeepsBearerTokenOffArgumentsAndPersistsFailures() throws {
    let fixture = try NotificationFixture()
    defer { fixture.remove() }
    let argumentsURL = fixture.root.appendingPathComponent("arguments.txt")
    let bodyURL = fixture.root.appendingPathComponent("body.json")
    let curlConfigURL = fixture.root.appendingPathComponent("curl-config.txt")
    let fakeCurl = fixture.root.appendingPathComponent("fake-curl")
    let script = """
        #!/bin/sh
        /usr/bin/printf '%s\n' "$@" > '\(argumentsURL.path)'
        previous=''
        for argument in "$@"; do
          if [ "$previous" = '--config' ]; then
            /bin/cp "$argument" '\(curlConfigURL.path)'
          fi
          previous="$argument"
        done
        /bin/cat > '\(bodyURL.path)'
        exit 0
        """
    try Data((script + "\n").utf8).write(to: fakeCurl)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCurl.path)
    let token = "tk_delivery-secret.789"
    try Data((token + "\n").utf8).write(to: fixture.tokenURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.tokenURL.path)
    let service = NotificationService(curlExecutable: fakeCurl.path)
    let plan = try service.configurationPlan(
        server: "https://ntfy.example.test",
        topic: "private_topic_789",
        tokenFile: fixture.tokenURL,
        automaticKinds: [.completed],
        configuration: fixture.configuration,
        baseURL: fixture.root
    )
    _ = try service.applyConfiguration(
        plan,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        confirmed: true
    )
    let delivered = try #require(try service.emitAutomatic(
        kind: .completed,
        title: "Index refreshed",
        message: "Indexed 12 threads.",
        source: "daemon",
        configuration: fixture.configuration,
        baseURL: fixture.root,
        now: Date(timeIntervalSince1970: 20)
    ))
    #expect(delivered.status == .delivered)
    #expect(delivered.attempts == 1)
    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8)
    #expect(!arguments.contains(token))
    #expect(!arguments.contains("Indexed 12 threads"))
    #expect(try String(contentsOf: curlConfigURL, encoding: .utf8).contains("Bearer \(token)"))
    let body = try String(contentsOf: bodyURL, encoding: .utf8)
    #expect(body.contains("\"topic\":\"private_topic_789\""))
    #expect(body.contains("\"priority\":3"))

    let failingService = NotificationService(curlExecutable: "/usr/bin/false")
    let pending = try failingService.emit(
        kind: .error,
        title: "Operation failed",
        message: "A safe error summary.",
        source: "cli",
        configuration: fixture.configuration,
        baseURL: fixture.root,
        automatic: false
    )
    let failed = try failingService.attemptDelivery(
        id: pending.id,
        configuration: fixture.configuration,
        baseURL: fixture.root,
        timeout: 1
    )
    #expect(failed.status == .failed)
    #expect(failed.attempts == 1)
    #expect(failed.lastError?.contains(token) == false)
}

private struct NotificationFixture {
    let root: URL
    let tokenURL: URL
    let configuration: SyncCodexConfiguration

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tokenURL = root.appendingPathComponent("ntfy-token")
        configuration = SyncCodexConfiguration(
            stateDirectory: root.appendingPathComponent("state").path,
            devices: [DeviceConfiguration(name: "mini", kind: .local, codexHome: root.path)]
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
