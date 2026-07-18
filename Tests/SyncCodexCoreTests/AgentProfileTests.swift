import Foundation
import Testing
@testable import SyncCodexCore

@Test func agentProfilesPersistRenderActivateBackupAndRejectStaleTargets() throws {
    let root = try agentProfileTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let codexHome = root.appendingPathComponent("codex", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    let agents = codexHome.appendingPathComponent("AGENTS.md")
    try Data("# Existing\n".utf8).write(to: agents)
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [DeviceConfiguration(name: "mini", kind: .local, codexHome: codexHome.path)]
    )
    let service = AgentProfileService()
    let setPlan = try service.setProfilePlan(
        name: "Work",
        content: "# Work rules\n\n- Protect customer data.\n",
        configuration: configuration,
        baseURL: root
    )
    #expect(setPlan.profile == "work")
    #expect(throws: AgentProfileError.self) {
        try service.apply(
            setPlan,
            configuration: configuration,
            baseURL: root,
            confirmed: false
        )
    }
    _ = try service.apply(
        setPlan,
        configuration: configuration,
        baseURL: root,
        confirmed: true,
        now: Date(timeIntervalSince1970: 10)
    )
    let assignPlan = try service.assignPlan(
        profile: "work",
        device: "mini",
        overlay: "# Mini overlay\n\n- Use the local simulator.\n",
        configuration: configuration,
        baseURL: root
    )
    _ = try service.apply(
        assignPlan,
        configuration: configuration,
        baseURL: root,
        confirmed: true,
        now: Date(timeIntervalSince1970: 20)
    )
    let stateURL = service.stateURL(configuration: configuration, baseURL: root)
    let attributes = try FileManager.default.attributesOfItem(atPath: stateURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let rendered = try service.renderedContent(
        device: "mini",
        configuration: configuration,
        baseURL: root
    )
    #expect(rendered.contains("# Work rules"))
    #expect(rendered.contains("<!-- sync-codex device overlay: mini -->"))
    #expect(rendered.hasSuffix("- Use the local simulator.\n"))

    let stalePlan = try service.activationPlan(
        device: "mini",
        configuration: configuration,
        baseURL: root
    )
    try Data("# Changed after plan\n".utf8).write(to: agents, options: .atomic)
    #expect(throws: AgentProfileError.self) {
        try service.activate(
            stalePlan,
            configuration: configuration,
            baseURL: root,
            confirmed: true
        )
    }

    let activation = try service.activationPlan(
        device: "mini",
        configuration: configuration,
        baseURL: root
    )
    #expect(throws: AgentProfileError.self) {
        try service.activate(
            activation,
            configuration: configuration,
            baseURL: root,
            confirmed: false
        )
    }
    let result = try service.activate(
        activation,
        configuration: configuration,
        baseURL: root,
        confirmed: true
    )
    #expect(result.changed)
    #expect(result.profile == "work")
    #expect(result.backupPath != nil)
    #expect(try String(contentsOf: agents, encoding: .utf8) == rendered)
    #expect(try String(contentsOfFile: result.backupPath!, encoding: .utf8) == "# Changed after plan\n")
    let noChanges = try service.activationPlan(
        device: "mini",
        configuration: configuration,
        baseURL: root
    )
    #expect(!noChanges.hasChanges)
    #expect(!noChanges.requiresConfirmation)
}

@Test func agentProfilePlansRejectInvalidReferencesAndStaleState() throws {
    let root = try agentProfileTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [DeviceConfiguration(name: "mini", kind: .local, codexHome: root.path)]
    )
    let service = AgentProfileService()
    #expect(throws: AgentProfileError.self) {
        try service.setProfilePlan(
            name: "bad profile!",
            content: "rules",
            configuration: configuration,
            baseURL: root
        )
    }
    #expect(throws: AgentProfileError.self) {
        try service.assignPlan(
            profile: "missing",
            device: "mini",
            overlay: nil,
            configuration: configuration,
            baseURL: root
        )
    }
    let plan = try service.setProfilePlan(
        name: "personal",
        content: "# Personal\n",
        configuration: configuration,
        baseURL: root
    )
    try service.save(
        AgentProfileState(profiles: [AgentProfile(name: "work", content: "# Work\n")]),
        configuration: configuration,
        baseURL: root
    )
    #expect(throws: AgentProfileError.self) {
        try service.apply(
            plan,
            configuration: configuration,
            baseURL: root,
            confirmed: true
        )
    }
}

@Test func agentProfileActivationUsesSSHAdapterAndSendsRenderedContentOnStdin() throws {
    let root = try agentProfileTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let snapshotURL = root.appendingPathComponent("snapshot.json")
    let resultURL = root.appendingPathComponent("result.json")
    let receivedURL = root.appendingPathComponent("received.md")
    let argumentsURL = root.appendingPathComponent("arguments.txt")
    try Serialization.encoder().encode(AgentFileSnapshot(
        exists: true,
        content: "# Old remote\n",
        path: "/Users/book/.codex/AGENTS.md"
    )).write(to: snapshotURL)
    try Serialization.encoder().encode(AgentWriteResult(
        path: "/Users/book/.codex/AGENTS.md",
        backupPath: "/Users/book/.codex/.sync-codex-backups/AGENTS-old.md"
    )).write(to: resultURL)
    let fakeSSH = root.appendingPathComponent("fake-ssh")
    let script = """
        #!/bin/sh
        /usr/bin/printf '%s\n' "$*" >> '\(argumentsURL.path)'
        case "$*" in
          *read*) /bin/cat '\(snapshotURL.path)' ;;
          *write*)
            /bin/cat > '\(receivedURL.path)'
            /bin/cat '\(resultURL.path)'
            ;;
          *) exit 2 ;;
        esac
        """
    try Data((script + "\n").utf8).write(to: fakeSSH)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    let configuration = SyncCodexConfiguration(
        stateDirectory: root.appendingPathComponent("state").path,
        devices: [
            DeviceConfiguration(
                name: "book",
                kind: .ssh,
                host: "book.example",
                codexHome: "/Users/book/.codex",
                executable: "/Users/book/bin/sync-codex"
            ),
        ]
    )
    let service = AgentProfileService(
        agentSyncService: AgentSyncService(sshExecutable: fakeSSH.path)
    )
    try service.save(
        AgentProfileState(
            profiles: [AgentProfile(name: "personal", content: "# Personal\n")],
            assignments: [
                AgentProfileAssignment(device: "book", profile: "personal", overlay: "- Laptop only\n"),
            ]
        ),
        configuration: configuration,
        baseURL: root
    )
    let plan = try service.activationPlan(
        device: "book",
        configuration: configuration,
        baseURL: root
    )
    let result = try service.activate(
        plan,
        configuration: configuration,
        baseURL: root,
        confirmed: true
    )
    #expect(result.backupPath?.contains("AGENTS-old.md") == true)
    let received = try String(contentsOf: receivedURL, encoding: .utf8)
    #expect(received.contains("# Personal"))
    #expect(received.contains("device overlay: book"))
    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8)
    #expect(arguments.contains("book.example"))
    #expect(arguments.contains("--stdin"))
    #expect(!arguments.contains("Laptop only"))
}

private func agentProfileTemporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}
