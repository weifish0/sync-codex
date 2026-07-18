import Foundation

public struct DeviceConfiguration: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case local
        case ssh
    }

    public var name: String
    public var kind: Kind
    public var host: String?
    public var codexHome: String
    public var executable: String
    public var codexExecutable: String?
    public var projectRoots: [String]?

    public init(
        name: String,
        kind: Kind,
        host: String? = nil,
        codexHome: String = "~/.codex",
        executable: String = "sync-codex",
        codexExecutable: String? = nil,
        projectRoots: [String]? = nil
    ) {
        self.name = name
        self.kind = kind
        self.host = host
        self.codexHome = codexHome
        self.executable = executable
        self.codexExecutable = codexExecutable
        self.projectRoots = projectRoots
    }
}

public struct SyncCodexConfiguration: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var stateDirectory: String
    public var devices: [DeviceConfiguration]

    public init(
        schemaVersion: Int = ConfigurationStore.currentSchemaVersion,
        stateDirectory: String = ".sync-codex",
        devices: [DeviceConfiguration]
    ) {
        self.schemaVersion = schemaVersion
        self.stateDirectory = stateDirectory
        self.devices = devices
    }
}

public struct ThreadRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var device: String
    public var title: String
    public var cwd: String
    public var createdAt: Date
    public var updatedAt: Date
    public var sourceFile: String
    public var codexVersion: String?
    public var source: String?
    public var gitBranch: String?
    public var gitCommit: String?
    public var gitRepositoryURL: String?
    public var archived: Bool?

    public init(
        id: String,
        device: String,
        title: String,
        cwd: String,
        createdAt: Date,
        updatedAt: Date,
        sourceFile: String,
        codexVersion: String? = nil,
        source: String? = nil,
        gitBranch: String? = nil,
        gitCommit: String? = nil,
        gitRepositoryURL: String? = nil,
        archived: Bool = false
    ) {
        self.id = id
        self.device = device
        self.title = title
        self.cwd = cwd
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceFile = sourceFile
        self.codexVersion = codexVersion
        self.source = source
        self.gitBranch = gitBranch
        self.gitCommit = gitCommit
        self.gitRepositoryURL = gitRepositoryURL
        self.archived = archived
    }

    public var isArchived: Bool { archived == true }
}

public struct ThreadIndex: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var generatedAt: Date
    public var threads: [ThreadRecord]

    public init(schemaVersion: Int = 1, generatedAt: Date = Date(), threads: [ThreadRecord]) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.threads = threads
    }
}
