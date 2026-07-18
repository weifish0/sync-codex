import CryptoKit
import Foundation
import Security

public struct PairingTokenSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var scopes: [String]
    public var createdAt: Date
    public var expiresAt: Date
    public var revokedAt: Date?

    public var active: Bool { revokedAt == nil && expiresAt > Date() }
}

public struct PairingCreatePlan: Codable, Equatable, Sendable {
    public var label: String
    public var scopes: [String]
    public var timeToLive: TimeInterval
    public var expectedStateHash: String
    public var requiresConfirmation: Bool
}

public struct PairingCredential: Codable, Equatable, Sendable {
    public var token: String
    public var summary: PairingTokenSummary
}

public struct PairingRevokePlan: Codable, Equatable, Sendable {
    public var id: String
    public var expectedStateHash: String
    public var hasChanges: Bool
    public var requiresConfirmation: Bool
}

public enum PairingError: Error, CustomStringConvertible {
    case confirmationRequired
    case invalidLabel(String)
    case invalidToken
    case invalidTTL(TimeInterval)
    case notFound(String)
    case randomGenerationFailed(Int32)
    case stalePlan
    case unsupportedSchema(Int)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "pairing changes access credentials; pass --apply --confirm after reviewing the plan"
        case .invalidLabel(let value):
            return "invalid pairing label '\(value)'; use 1-80 printable characters"
        case .invalidToken:
            return "invalid, expired, or revoked capability token"
        case .invalidTTL(let value):
            return "pairing TTL must be between 300 and 31536000 seconds: \(value)"
        case .notFound(let id):
            return "pairing token not found: \(id)"
        case .randomGenerationFailed(let status):
            return "secure capability token generation failed: \(status)"
        case .stalePlan:
            return "pairing state changed after planning; generate a new plan"
        case .unsupportedSchema(let version):
            return "unsupported pairing state schema version \(version)"
        }
    }
}

public struct PairingService {
    public static let dashboardReadScope = "dashboard.read"

    private let fileManager: FileManager
    private let stateLock: HubStateLock
    private let tokenGenerator: () throws -> String

    public init(
        fileManager: FileManager = .default,
        stateLock: HubStateLock = HubStateLock(),
        tokenGenerator: @escaping () throws -> String = PairingService.secureToken
    ) {
        self.fileManager = fileManager
        self.stateLock = stateLock
        self.tokenGenerator = tokenGenerator
    }

    public func createPlan(
        label: String,
        timeToLive: TimeInterval,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> PairingCreatePlan {
        try validate(label: label)
        try validate(timeToLive: timeToLive)
        return PairingCreatePlan(
            label: label,
            scopes: [Self.dashboardReadScope],
            timeToLive: timeToLive,
            expectedStateHash: try stateHash(configuration: configuration, baseURL: baseURL),
            requiresConfirmation: true
        )
    }

    public func applyCreate(
        _ plan: PairingCreatePlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool,
        now: Date = Date()
    ) throws -> PairingCredential {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "pairing create"
        ) {
            guard confirmed else { throw PairingError.confirmationRequired }
            guard try stateHash(configuration: configuration, baseURL: baseURL)
                    == plan.expectedStateHash else { throw PairingError.stalePlan }
            try validate(label: plan.label)
            try validate(timeToLive: plan.timeToLive)
            guard plan.scopes == [Self.dashboardReadScope] else { throw PairingError.invalidToken }
            let token = try tokenGenerator()
            guard token.hasPrefix("scx_"), token.utf8.count >= 40 else { throw PairingError.invalidToken }
            var state = try loadState(configuration: configuration, baseURL: baseURL)
            let tokenHash = ContentHash.sha256(token)
            guard !state.entries.contains(where: { constantTimeEqual($0.tokenHash, tokenHash) }) else {
                throw PairingError.invalidToken
            }
            let summary = PairingTokenSummary(
                id: UUID().uuidString.lowercased(),
                label: plan.label,
                scopes: plan.scopes,
                createdAt: now,
                expiresAt: now.addingTimeInterval(plan.timeToLive),
                revokedAt: nil
            )
            state.entries.append(PairingTokenEntry(summary: summary, tokenHash: tokenHash))
            try save(state, configuration: configuration, baseURL: baseURL)
            return PairingCredential(token: token, summary: summary)
        }
    }

    public func list(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> [PairingTokenSummary] {
        try loadState(configuration: configuration, baseURL: baseURL).entries
            .map(\.summary)
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id < $1.id
            }
    }

    public func revokePlan(
        id: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> PairingRevokePlan {
        let state = try loadState(configuration: configuration, baseURL: baseURL)
        guard let entry = state.entries.first(where: { $0.summary.id == id }) else {
            throw PairingError.notFound(id)
        }
        let hasChanges = entry.summary.revokedAt == nil
        return PairingRevokePlan(
            id: id,
            expectedStateHash: try stateHash(configuration: configuration, baseURL: baseURL),
            hasChanges: hasChanges,
            requiresConfirmation: hasChanges
        )
    }

    public func applyRevoke(
        _ plan: PairingRevokePlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool,
        now: Date = Date()
    ) throws -> PairingTokenSummary {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "pairing revoke"
        ) {
            guard try stateHash(configuration: configuration, baseURL: baseURL)
                    == plan.expectedStateHash else { throw PairingError.stalePlan }
            var state = try loadState(configuration: configuration, baseURL: baseURL)
            guard let index = state.entries.firstIndex(where: { $0.summary.id == plan.id }) else {
                throw PairingError.notFound(plan.id)
            }
            if state.entries[index].summary.revokedAt == nil {
                guard confirmed else { throw PairingError.confirmationRequired }
                state.entries[index].summary.revokedAt = now
                try save(state, configuration: configuration, baseURL: baseURL)
            }
            return state.entries[index].summary
        }
    }

    public func validate(
        token: String,
        scope: String = PairingService.dashboardReadScope,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        now: Date = Date()
    ) throws {
        guard token.hasPrefix("scx_"), token.utf8.count <= 256 else { throw PairingError.invalidToken }
        let hash = ContentHash.sha256(token)
        let matches = try loadState(configuration: configuration, baseURL: baseURL).entries.filter {
            constantTimeEqual($0.tokenHash, hash)
        }
        guard matches.contains(where: {
            $0.summary.revokedAt == nil && $0.summary.expiresAt > now && $0.summary.scopes.contains(scope)
        }) else { throw PairingError.invalidToken }
    }

    public func stateURL(configuration: SyncCodexConfiguration, baseURL: URL) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("pairing.json")
    }

    private func loadState(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> PairingState {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return PairingState() }
        let state = try Serialization.decoder().decode(PairingState.self, from: Data(contentsOf: url))
        guard state.schemaVersion == 1 else { throw PairingError.unsupportedSchema(state.schemaVersion) }
        return state
    }

    private func save(
        _ state: PairingState,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(state),
            to: stateURL(configuration: configuration, baseURL: baseURL)
        )
    }

    private func stateHash(configuration: SyncCodexConfiguration, baseURL: URL) throws -> String {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return "missing" }
        return ContentHash.sha256(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    private func validate(label: String) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == label, (1...80).contains(label.count),
              label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw PairingError.invalidLabel(label)
        }
    }

    private func validate(timeToLive: TimeInterval) throws {
        guard timeToLive.isFinite, (300...31_536_000).contains(timeToLive) else {
            throw PairingError.invalidTTL(timeToLive)
        }
    }

    private func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard !left.isEmpty, !right.isEmpty else { return false }
        var difference = UInt8(left.count == right.count ? 0 : 1)
        for index in 0..<max(left.count, right.count) {
            difference |= left[index % left.count] ^ right[index % right.count]
        }
        return difference == 0
    }

    public static func secureToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw PairingError.randomGenerationFailed(status) }
        let value = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "scx_\(value)"
    }
}

private struct PairingState: Codable {
    var schemaVersion = 1
    var entries: [PairingTokenEntry] = []
}

private struct PairingTokenEntry: Codable {
    var summary: PairingTokenSummary
    var tokenHash: String
}
