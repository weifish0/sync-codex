import Foundation

public enum NotificationEventKind: String, Codable, CaseIterable, Sendable {
    case approvalRequired
    case completed
    case error
}

public struct NotificationConfiguration: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var server: String
    public var topic: String
    public var tokenFile: String
    public var automaticKinds: [NotificationEventKind]

    public init(
        schemaVersion: Int = 1,
        server: String,
        topic: String,
        tokenFile: String,
        automaticKinds: [NotificationEventKind] = NotificationEventKind.allCases
    ) {
        self.schemaVersion = schemaVersion
        self.server = server
        self.topic = topic
        self.tokenFile = tokenFile
        self.automaticKinds = automaticKinds
    }
}

public struct NotificationConfigurationPlan: Codable, Equatable, Sendable {
    public var configuration: NotificationConfiguration
    public var expectedStateHash: String
    public var expectedTokenHash: String
    public var changes: [String]
    public var requiresConfirmation: Bool

    public init(
        configuration: NotificationConfiguration,
        expectedStateHash: String,
        expectedTokenHash: String,
        changes: [String],
        requiresConfirmation: Bool
    ) {
        self.configuration = configuration
        self.expectedStateHash = expectedStateHash
        self.expectedTokenHash = expectedTokenHash
        self.changes = changes
        self.requiresConfirmation = requiresConfirmation
    }

    public var hasChanges: Bool { !changes.isEmpty }
}

public struct NotificationEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: NotificationEventKind
    public var title: String
    public var message: String
    public var source: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        kind: NotificationEventKind,
        title: String,
        message: String,
        source: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.source = source
        self.createdAt = createdAt
    }
}

public enum NotificationDeliveryStatus: String, Codable, Sendable {
    case delivered
    case failed
    case pending
}

public struct NotificationRecord: Codable, Equatable, Sendable, Identifiable {
    public var event: NotificationEvent
    public var status: NotificationDeliveryStatus
    public var attempts: Int
    public var lastAttemptAt: Date?
    public var deliveredAt: Date?
    public var lastError: String?

    public init(
        event: NotificationEvent,
        status: NotificationDeliveryStatus = .pending,
        attempts: Int = 0,
        lastAttemptAt: Date? = nil,
        deliveredAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.event = event
        self.status = status
        self.attempts = attempts
        self.lastAttemptAt = lastAttemptAt
        self.deliveredAt = deliveredAt
        self.lastError = lastError
    }

    public var id: String { event.id }
}

public enum NotificationError: Error, CustomStringConvertible {
    case confirmationRequired
    case deliveryFailed(String)
    case invalidEvent(String)
    case invalidServer(String)
    case invalidToken(String)
    case invalidTopic(String)
    case missingConfiguration(String)
    case recordNotFound(String)
    case stalePlan
    case unsupportedSchema(Int)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "notification configuration or delivery requires --apply --confirm"
        case .deliveryFailed(let message):
            return "notification delivery failed: \(message)"
        case .invalidEvent(let message):
            return "invalid notification event: \(message)"
        case .invalidServer(let server):
            return "invalid notification server '\(server)'; use an HTTPS root URL"
        case .invalidToken(let path):
            return "notification token file must be a private regular file containing a valid token: \(path)"
        case .invalidTopic(let topic):
            return "invalid notification topic '\(topic)'"
        case .missingConfiguration(let path):
            return "notification delivery is not configured at \(path)"
        case .recordNotFound(let id):
            return "notification record not found: \(id)"
        case .stalePlan:
            return "notification configuration, token, or outbox record changed after planning"
        case .unsupportedSchema(let version):
            return "unsupported notification configuration schema version \(version)"
        }
    }
}

public struct NotificationService {
    private let processRunner: ProcessRunner
    private let curlExecutable: String
    private let fileManager: FileManager
    private let stateLock: HubStateLock

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        curlExecutable: String = "/usr/bin/curl",
        fileManager: FileManager = .default,
        stateLock: HubStateLock = HubStateLock()
    ) {
        self.processRunner = processRunner
        self.curlExecutable = curlExecutable
        self.fileManager = fileManager
        self.stateLock = stateLock
    }

    public func configurationPlan(
        server: String,
        topic: String,
        tokenFile: URL,
        automaticKinds: [NotificationEventKind],
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> NotificationConfigurationPlan {
        let normalized = try validatedConfiguration(NotificationConfiguration(
            server: server,
            topic: topic,
            tokenFile: tokenFile.standardizedFileURL.path,
            automaticKinds: Array(Set(automaticKinds)).sorted { $0.rawValue < $1.rawValue }
        ))
        let tokenHash = try validatedToken(at: tokenFile.standardizedFileURL).hash
        let current: NotificationConfiguration?
        if fileManager.fileExists(atPath: configurationURL(
            configuration: configuration,
            baseURL: baseURL
        ).path) {
            current = try loadConfiguration(configuration: configuration, baseURL: baseURL)
        } else {
            current = nil
        }
        let changes = current == normalized ? [] : [
            current == nil ? "create ntfy notification configuration" : "update ntfy notification configuration",
        ]
        return NotificationConfigurationPlan(
            configuration: normalized,
            expectedStateHash: try configurationHash(configuration: configuration, baseURL: baseURL),
            expectedTokenHash: tokenHash,
            changes: changes,
            requiresConfirmation: !changes.isEmpty
        )
    }

    public func applyConfiguration(
        _ plan: NotificationConfigurationPlan,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        confirmed: Bool
    ) throws -> NotificationConfiguration {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "notification configuration"
        ) {
            guard try configurationHash(configuration: configuration, baseURL: baseURL)
                    == plan.expectedStateHash else { throw NotificationError.stalePlan }
            let tokenURL = URL(fileURLWithPath: plan.configuration.tokenFile)
            guard try validatedToken(at: tokenURL).hash == plan.expectedTokenHash else {
                throw NotificationError.stalePlan
            }
            guard plan.hasChanges else { return plan.configuration }
            guard confirmed else { throw NotificationError.confirmationRequired }
            let value = try validatedConfiguration(plan.configuration)
            try SecureFileSystem.writePrivate(
                Serialization.encoder().encode(value),
                to: configurationURL(configuration: configuration, baseURL: baseURL)
            )
            return value
        }
    }

    public func loadConfiguration(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> NotificationConfiguration {
        let url = configurationURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else {
            throw NotificationError.missingConfiguration(url.path)
        }
        return try validatedConfiguration(
            Serialization.decoder().decode(
                NotificationConfiguration.self,
                from: Data(contentsOf: url)
            )
        )
    }

    @discardableResult
    public func enqueue(
        _ event: NotificationEvent,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> NotificationRecord {
        try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "notification enqueue"
        ) {
            try validate(event)
            let record = NotificationRecord(event: event)
            try save(record, configuration: configuration, baseURL: baseURL)
            return record
        }
    }

    public func emit(
        kind: NotificationEventKind,
        title: String,
        message: String,
        source: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        automatic: Bool = true,
        now: Date = Date()
    ) throws -> NotificationRecord {
        let event = NotificationEvent(
            kind: kind,
            title: title,
            message: message,
            source: source,
            createdAt: now
        )
        let pending = try enqueue(event, configuration: configuration, baseURL: baseURL)
        guard automatic,
              let delivery = try? loadConfiguration(configuration: configuration, baseURL: baseURL),
              delivery.automaticKinds.contains(kind) else { return pending }
        return try attemptDelivery(
            id: pending.id,
            configuration: configuration,
            baseURL: baseURL,
            timeout: 15,
            now: now
        )
    }

    /// Emits an event only when notifications are configured and the event kind is enabled.
    /// This keeps periodic jobs from accumulating an outbox on installations that opted out.
    public func emitAutomatic(
        kind: NotificationEventKind,
        title: String,
        message: String,
        source: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        now: Date = Date()
    ) throws -> NotificationRecord? {
        let url = configurationURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let delivery = try loadConfiguration(configuration: configuration, baseURL: baseURL)
        guard delivery.automaticKinds.contains(kind) else { return nil }
        return try emit(
            kind: kind,
            title: title,
            message: message,
            source: source,
            configuration: configuration,
            baseURL: baseURL,
            automatic: true,
            now: now
        )
    }

    public func attemptDelivery(
        id: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval,
        now: Date = Date()
    ) throws -> NotificationRecord {
        guard timeout > 0 else { throw NotificationError.deliveryFailed("timeout must be positive") }
        return try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "notification delivery"
        ) {
            var record = try loadRecord(id, configuration: configuration, baseURL: baseURL)
            if record.status == .delivered { return record }
            let delivery = try loadConfiguration(configuration: configuration, baseURL: baseURL)
            let tokenURL = URL(fileURLWithPath: delivery.tokenFile)
            let token = try validatedToken(at: tokenURL).value
            record.attempts += 1
            record.lastAttemptAt = now
            do {
                try publish(
                    record.event,
                    delivery: delivery,
                    token: token,
                    timeout: timeout
                )
                record.status = .delivered
                record.deliveredAt = now
                record.lastError = nil
            } catch {
                record.status = .failed
                record.lastError = bounded(String(describing: error), limit: 500)
            }
            try save(record, configuration: configuration, baseURL: baseURL)
            return record
        }
    }

    public func list(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> [NotificationRecord] {
        let directory = recordsDirectory(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "json" }
        .map { try Serialization.decoder().decode(NotificationRecord.self, from: Data(contentsOf: $0)) }
        .sorted {
            if $0.event.createdAt != $1.event.createdAt { return $0.event.createdAt > $1.event.createdAt }
            return $0.id < $1.id
        }
    }

    public func loadRecord(
        _ id: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> NotificationRecord {
        guard validIdentifier(id) else { throw NotificationError.recordNotFound(id) }
        let url = recordURL(id, configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else {
            throw NotificationError.recordNotFound(id)
        }
        return try Serialization.decoder().decode(NotificationRecord.self, from: Data(contentsOf: url))
    }

    public func configurationURL(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        stateDirectory(configuration: configuration, baseURL: baseURL)
            .appendingPathComponent("notification-config.json")
    }

    public func recordsDirectory(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        stateDirectory(configuration: configuration, baseURL: baseURL)
            .appendingPathComponent("notifications", isDirectory: true)
    }

    private func save(
        _ record: NotificationRecord,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        try validate(record.event)
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(record),
            to: recordURL(record.id, configuration: configuration, baseURL: baseURL)
        )
    }

    private func publish(
        _ event: NotificationEvent,
        delivery: NotificationConfiguration,
        token: String,
        timeout: TimeInterval
    ) throws {
        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent("sync-codex-notify-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: temporary) }
        try SecureFileSystem.createPrivateDirectory(at: temporary)
        let curlConfigurationURL = temporary.appendingPathComponent("curl.conf")
        let curlConfiguration = "header = \"Authorization: Bearer \(token)\"\n"
        try SecureFileSystem.writePrivate(Data(curlConfiguration.utf8), to: curlConfigurationURL)
        let payload = NtfyPayload(
            topic: delivery.topic,
            message: event.message,
            title: event.title,
            priority: priority(for: event.kind),
            tags: tags(for: event.kind)
        )
        _ = try processRunner.run(
            executable: curlExecutable,
            arguments: [
                "--silent", "--show-error", "--fail-with-body",
                "--max-time", String(Int(timeout.rounded(.up))),
                "--config", curlConfigurationURL.path,
                "--header", "Content-Type: application/json",
                "--data-binary", "@-",
                delivery.server,
            ],
            input: try Serialization.encoder(pretty: false).encode(payload),
            timeout: timeout + 2
        )
    }

    private func validatedConfiguration(
        _ value: NotificationConfiguration
    ) throws -> NotificationConfiguration {
        guard value.schemaVersion == 1 else {
            throw NotificationError.unsupportedSchema(value.schemaVersion)
        }
        guard let components = URLComponents(string: value.server),
              components.scheme == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            throw NotificationError.invalidServer(value.server)
        }
        guard validTopic(value.topic) else { throw NotificationError.invalidTopic(value.topic) }
        guard !value.automaticKinds.isEmpty else {
            throw NotificationError.invalidEvent("select at least one automatic event kind")
        }
        var result = value
        result.server = value.server.hasSuffix("/") ? value.server : value.server + "/"
        result.automaticKinds = Array(Set(value.automaticKinds)).sorted { $0.rawValue < $1.rawValue }
        return result
    }

    private func validatedToken(at url: URL) throws -> (value: String, hash: String) {
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        let permissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              let permissions, permissions & 0o077 == 0,
              let value = try? String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              (16...512).contains(value.count),
              value.allSatisfy({
                  $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".")
              }) else { throw NotificationError.invalidToken(url.path) }
        return (value, ContentHash.sha256(value))
    }

    private func validate(_ event: NotificationEvent) throws {
        guard validIdentifier(event.id) else { throw NotificationError.invalidEvent("invalid identifier") }
        guard !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              event.title.utf8.count <= 120 else {
            throw NotificationError.invalidEvent("title must contain 1-120 UTF-8 bytes")
        }
        guard !event.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              event.message.utf8.count <= 500 else {
            throw NotificationError.invalidEvent("message must contain 1-500 UTF-8 bytes")
        }
        guard !event.source.isEmpty, event.source.utf8.count <= 100 else {
            throw NotificationError.invalidEvent("source must contain 1-100 UTF-8 bytes")
        }
    }

    private func validTopic(_ value: String) -> Bool {
        (8...128).contains(value.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    private func validIdentifier(_ value: String) -> Bool {
        (1...64).contains(value.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
        }
    }

    private func recordURL(
        _ id: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        recordsDirectory(configuration: configuration, baseURL: baseURL)
            .appendingPathComponent("\(id).json")
    }

    private func stateDirectory(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
    }

    private func configurationHash(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> String {
        let url = configurationURL(configuration: configuration, baseURL: baseURL)
        guard fileManager.fileExists(atPath: url.path) else { return "missing" }
        return ContentHash.sha256(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    private func priority(for kind: NotificationEventKind) -> Int {
        switch kind {
        case .completed: 3
        case .approvalRequired: 4
        case .error: 5
        }
    }

    private func tags(for kind: NotificationEventKind) -> [String] {
        switch kind {
        case .completed: ["heavy_check_mark"]
        case .approvalRequired: ["bell"]
        case .error: ["warning"]
        }
    }

    private func bounded(_ value: String, limit: Int) -> String {
        String(value.prefix(limit))
    }
}

private struct NtfyPayload: Codable {
    var topic: String
    var message: String
    var title: String
    var priority: Int
    var tags: [String]
}
