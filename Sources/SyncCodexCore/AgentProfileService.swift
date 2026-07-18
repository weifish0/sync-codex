import Foundation

public struct AgentProfile: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var content: String
    public var updatedAt: Date

    public init(name: String, content: String, updatedAt: Date = Date()) {
        self.name = name
        self.content = content
        self.updatedAt = updatedAt
    }

    public var id: String { name }
}

public struct AgentProfileAssignment: Codable, Equatable, Sendable, Identifiable {
    public var device: String
    public var profile: String
    public var overlay: String?
    public var updatedAt: Date

    public init(
        device: String,
        profile: String,
        overlay: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.device = device
        self.profile = profile
        self.overlay = overlay
        self.updatedAt = updatedAt
    }

    public var id: String { device }
}

public struct AgentProfileState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var profiles: [AgentProfile]
    public var assignments: [AgentProfileAssignment]

    public init(
        schemaVersion: Int = 1,
        profiles: [AgentProfile] = [],
        assignments: [AgentProfileAssignment] = []
    ) {
        self.schemaVersion = schemaVersion
        self.profiles = profiles
        self.assignments = assignments
    }
}

public struct AgentProfileMutationPlan: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case assignDevice
        case setProfile
    }

    public var action: Action
    public var profile: String
    public var device: String?
    public var content: String?
    public var overlay: String?
    public var expectedStateHash: String
    public var changes: [String]
    public var requiresConfirmation: Bool

    public init(
        action: Action,
        profile: String,
        device: String?,
        content: String?,
        overlay: String?,
        expectedStateHash: String,
        changes: [String],
        requiresConfirmation: Bool
    ) {
        self.action = action
        self.profile = profile
        self.device = device
        self.content = content
        self.overlay = overlay
        self.expectedStateHash = expectedStateHash
        self.changes = changes
        self.requiresConfirmation = requiresConfirmation
    }

    public var hasChanges: Bool { !changes.isEmpty }
}

public struct AgentProfileActivationPlan: Codable, Equatable, Sendable {
    public var device: String
    public var profile: String
    public var renderedContent: String
    public var renderedHash: String
    public var expectedTargetHash: String
    public var targetExists: Bool
    public var expectedStateHash: String
    public var requiresConfirmation: Bool

    public init(
        device: String,
        profile: String,
        renderedContent: String,
        renderedHash: String,
        expectedTargetHash: String,
        targetExists: Bool,
        expectedStateHash: String,
        requiresConfirmation: Bool
    ) {
        self.device = device
        self.profile = profile
        self.renderedContent = renderedContent
        self.renderedHash = renderedHash
        self.expectedTargetHash = expectedTargetHash
        self.targetExists = targetExists
        self.expectedStateHash = expectedStateHash
        self.requiresConfirmation = requiresConfirmation
    }

    public var hasChanges: Bool { expectedTargetHash != renderedHash || !targetExists }
}

public struct AgentProfileActivationResult: Codable, Equatable, Sendable {
    public var device: String
    public var profile: String
    public var hash: String
    public var changed: Bool
    public var path: String
    public var backupPath: String?

    public init(
        device: String,
        profile: String,
        hash: String,
        changed: Bool,
        path: String,
        backupPath: String?
    ) {
        self.device = device
        self.profile = profile
        self.hash = hash
        self.changed = changed
        self.path = path
        self.backupPath = backupPath
    }
}

public enum AgentProfileError: Error, CustomStringConvertible {
    case confirmationRequired
    case duplicateAssignment(String)
    case duplicateProfile(String)
    case emptyProfile(String)
    case invalidName(String)
    case stalePlan
    case unknownDevice(String)
    case unknownProfile(String)
    case unassignedDevice(String)
    case unsupportedSchema(Int)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "profile changes require --apply --confirm after reviewing the plan"
        case .duplicateAssignment(let device):
            return "AGENTS profile state contains duplicate assignment for device '\(device)'"
        case .duplicateProfile(let profile):
            return "AGENTS profile state contains duplicate profile '\(profile)'"
        case .emptyProfile(let profile):
            return "AGENTS profile '\(profile)' cannot be empty"
        case .invalidName(let name):
            return "invalid AGENTS profile name '\(name)'; use 1-32 lowercase letters, numbers, '-' or '_'"
        case .stalePlan:
            return "AGENTS profile state or target AGENTS.md changed after planning; generate a new plan"
        case .unknownDevice(let device):
            return "unknown device: \(device)"
        case .unknownProfile(let profile):
            return "unknown AGENTS profile: \(profile)"
        case .unassignedDevice(let device):
            return "device '\(device)' has no assigned AGENTS profile"
        case .unsupportedSchema(let version):
            return "unsupported AGENTS profile schema version \(version)"
        }
    }
}

public struct AgentProfileService {
    private let agentSyncService: AgentSyncService
    private let stateLock: HubStateLock
    private let fileManager: FileManager

    public init(
        agentSyncService: AgentSyncService = AgentSyncService(),
        stateLock: HubStateLock = HubStateLock(),
        fileManager: FileManager = .default
    ) {
        self.agentSyncService = agentSyncService
        self.stateLock = stateLock
        self.fileManager = fileManager
    }

    public func load(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentProfileState {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return AgentProfileState() }
        let state = try Serialization.decoder().decode(
            AgentProfileState.self,
            from: Data(contentsOf: url)
        )
        try validate(state)
        return state
    }

    public func setProfilePlan(
        name: String,
        content: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentProfileMutationPlan {
        let profile = try normalizedName(name)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentProfileError.emptyProfile(profile)
        }
        let state = try load(configuration: configuration, baseURL: baseURL)
        let existing = state.profiles.first { $0.name == profile }
        let changes = existing?.content == content ? [] : [
            existing == nil ? "create profile '\(profile)'" : "update profile '\(profile)'",
        ]
        return AgentProfileMutationPlan(
            action: .setProfile,
            profile: profile,
            device: nil,
            content: content,
            overlay: nil,
            expectedStateHash: try stateHash(configuration: configuration, baseURL: baseURL),
            changes: changes,
            requiresConfirmation: !changes.isEmpty
        )
    }

    public func assignPlan(
        profile name: String,
        device: String,
        overlay: String?,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentProfileMutationPlan {
        let profile = try normalizedName(name)
        _ = try configuredDevice(named: device, configuration: configuration)
        let state = try load(configuration: configuration, baseURL: baseURL)
        guard state.profiles.contains(where: { $0.name == profile }) else {
            throw AgentProfileError.unknownProfile(profile)
        }
        let normalizedOverlay = normalizedOptionalContent(overlay)
        let existing = state.assignments.first { $0.device == device }
        let changes = existing?.profile == profile && existing?.overlay == normalizedOverlay ? [] : [
            "assign profile '\(profile)' to device '\(device)'"
                + (normalizedOverlay == nil ? " without overlay" : " with device overlay"),
        ]
        return AgentProfileMutationPlan(
            action: .assignDevice,
            profile: profile,
            device: device,
            content: nil,
            overlay: normalizedOverlay,
            expectedStateHash: try stateHash(configuration: configuration, baseURL: baseURL),
            changes: changes,
            requiresConfirmation: !changes.isEmpty
        )
    }

    public func apply(
        _ plan: AgentProfileMutationPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool,
        now: Date = Date()
    ) throws -> AgentProfileState {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "AGENTS profile mutation"
        ) {
            guard try stateHash(configuration: configuration, baseURL: baseURL)
                    == plan.expectedStateHash else { throw AgentProfileError.stalePlan }
            var state = try load(configuration: configuration, baseURL: baseURL)
            guard plan.hasChanges else { return state }
            guard confirmed else { throw AgentProfileError.confirmationRequired }
            switch plan.action {
            case .setProfile:
                guard let content = plan.content else { throw AgentProfileError.emptyProfile(plan.profile) }
                state.profiles.removeAll { $0.name == plan.profile }
                state.profiles.append(AgentProfile(name: plan.profile, content: content, updatedAt: now))
                state.profiles.sort { $0.name < $1.name }
            case .assignDevice:
                guard let device = plan.device else { throw AgentProfileError.unknownDevice("") }
                _ = try configuredDevice(named: device, configuration: configuration)
                guard state.profiles.contains(where: { $0.name == plan.profile }) else {
                    throw AgentProfileError.stalePlan
                }
                state.assignments.removeAll { $0.device == device }
                state.assignments.append(AgentProfileAssignment(
                    device: device,
                    profile: plan.profile,
                    overlay: plan.overlay,
                    updatedAt: now
                ))
                state.assignments.sort { $0.device < $1.device }
            }
            try save(state, configuration: configuration, baseURL: baseURL)
            return state
        }
    }

    public func renderedContent(
        device: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> String {
        _ = try configuredDevice(named: device, configuration: configuration)
        let state = try load(configuration: configuration, baseURL: baseURL)
        guard let assignment = state.assignments.first(where: { $0.device == device }) else {
            throw AgentProfileError.unassignedDevice(device)
        }
        guard let profile = state.profiles.first(where: { $0.name == assignment.profile }) else {
            throw AgentProfileError.unknownProfile(assignment.profile)
        }
        return render(profile: profile, assignment: assignment)
    }

    public func activationPlan(
        device name: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> AgentProfileActivationPlan {
        let device = try configuredDevice(named: name, configuration: configuration)
        let state = try load(configuration: configuration, baseURL: baseURL)
        guard let assignment = state.assignments.first(where: { $0.device == name }) else {
            throw AgentProfileError.unassignedDevice(name)
        }
        guard let profile = state.profiles.first(where: { $0.name == assignment.profile }) else {
            throw AgentProfileError.unknownProfile(assignment.profile)
        }
        let rendered = render(profile: profile, assignment: assignment)
        let target = try agentSyncService.read(device: device, baseURL: baseURL)
        let renderedHash = ContentHash.sha256(rendered)
        let changes = !target.exists || target.hash != renderedHash
        return AgentProfileActivationPlan(
            device: name,
            profile: profile.name,
            renderedContent: rendered,
            renderedHash: renderedHash,
            expectedTargetHash: target.hash,
            targetExists: target.exists,
            expectedStateHash: try stateHash(configuration: configuration, baseURL: baseURL),
            requiresConfirmation: changes
        )
    }

    public func activate(
        _ plan: AgentProfileActivationPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> AgentProfileActivationResult {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "AGENTS profile activation"
        ) {
            guard try stateHash(configuration: configuration, baseURL: baseURL)
                    == plan.expectedStateHash else { throw AgentProfileError.stalePlan }
            let device = try configuredDevice(named: plan.device, configuration: configuration)
            let target = try agentSyncService.read(device: device, baseURL: baseURL)
            guard target.exists == plan.targetExists,
                  target.hash == plan.expectedTargetHash else { throw AgentProfileError.stalePlan }
            guard plan.hasChanges else {
                return AgentProfileActivationResult(
                    device: plan.device,
                    profile: plan.profile,
                    hash: plan.renderedHash,
                    changed: false,
                    path: target.path,
                    backupPath: nil
                )
            }
            guard confirmed else { throw AgentProfileError.confirmationRequired }
            let rendered = try renderedContent(
                device: plan.device,
                configuration: configuration,
                baseURL: baseURL
            )
            guard ContentHash.sha256(rendered) == plan.renderedHash else {
                throw AgentProfileError.stalePlan
            }
            let write = try agentSyncService.write(rendered, device: device, baseURL: baseURL)
            return AgentProfileActivationResult(
                device: plan.device,
                profile: plan.profile,
                hash: plan.renderedHash,
                changed: true,
                path: write.path,
                backupPath: write.backupPath
            )
        }
    }

    public func stateURL(configuration: SyncCodexConfiguration, baseURL: URL) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("agent-profiles.json")
    }

    public func save(
        _ state: AgentProfileState,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        try validate(state)
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(state),
            to: stateURL(configuration: configuration, baseURL: baseURL)
        )
    }

    private func validate(_ state: AgentProfileState) throws {
        guard state.schemaVersion == 1 else {
            throw AgentProfileError.unsupportedSchema(state.schemaVersion)
        }
        var profileNames = Set<String>()
        for profile in state.profiles {
            let normalized = try normalizedName(profile.name)
            guard normalized == profile.name else { throw AgentProfileError.invalidName(profile.name) }
            guard profileNames.insert(profile.name).inserted else {
                throw AgentProfileError.duplicateProfile(profile.name)
            }
            guard !profile.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentProfileError.emptyProfile(profile.name)
            }
        }
        var devices = Set<String>()
        for assignment in state.assignments {
            guard devices.insert(assignment.device).inserted else {
                throw AgentProfileError.duplicateAssignment(assignment.device)
            }
            guard profileNames.contains(assignment.profile) else {
                throw AgentProfileError.unknownProfile(assignment.profile)
            }
        }
    }

    private func stateHash(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> String {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return "missing" }
        return ContentHash.sha256(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    private func configuredDevice(
        named name: String,
        configuration: SyncCodexConfiguration
    ) throws -> DeviceConfiguration {
        guard let device = configuration.devices.first(where: { $0.name == name }) else {
            throw AgentProfileError.unknownDevice(name)
        }
        return device
    }

    private func normalizedName(_ name: String) throws -> String {
        let normalized = name.lowercased()
        let allowed = normalized.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
        guard (1...32).contains(normalized.count), allowed else {
            throw AgentProfileError.invalidName(name)
        }
        return normalized
    }

    private func normalizedOptionalContent(_ content: String?) -> String? {
        guard let content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return content
    }

    private func render(
        profile: AgentProfile,
        assignment: AgentProfileAssignment
    ) -> String {
        let base = profile.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let overlay = normalizedOptionalContent(assignment.overlay) else { return base + "\n" }
        return """
            \(base)

            <!-- sync-codex device overlay: \(assignment.device) -->

            \(overlay.trimmingCharacters(in: .whitespacesAndNewlines))

            """
    }
}
