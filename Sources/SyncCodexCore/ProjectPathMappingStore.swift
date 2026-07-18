import Foundation

public struct ProjectPathMapping: Codable, Equatable, Sendable {
    public var device: String
    public var sourcePath: String
    public var destinationPath: String
    public var updatedAt: Date

    public init(
        device: String,
        sourcePath: String,
        destinationPath: String,
        updatedAt: Date = Date()
    ) {
        self.device = device
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.updatedAt = updatedAt
    }
}

public struct ProjectPathMappingState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var mappings: [ProjectPathMapping]

    public init(schemaVersion: Int = 1, mappings: [ProjectPathMapping] = []) {
        self.schemaVersion = schemaVersion
        self.mappings = mappings
    }
}

public enum ProjectPathMappingError: Error, CustomStringConvertible {
    case unsupportedSchema(Int)
    case pathMustBeAbsolute(String)
    case sourceCannotBeRoot
    case sourceEqualsDestination(String)
    case destinationDirectoryMissing(String)
    case mappingCycle
    case mappingNotFound(device: String, sourcePath: String)

    public var description: String {
        switch self {
        case .unsupportedSchema(let version):
            return "unsupported project path mapping schema version \(version)"
        case .pathMustBeAbsolute(let path):
            return "project path must be absolute: \(path)"
        case .sourceCannotBeRoot:
            return "project path mapping source cannot be the filesystem root"
        case .sourceEqualsDestination(let path):
            return "old and new project paths are identical: \(path)"
        case .destinationDirectoryMissing(let path):
            return "new project directory does not exist: \(path)"
        case .mappingCycle:
            return "project path mappings form a cycle"
        case .mappingNotFound(let device, let sourcePath):
            return "project path mapping not found for device '\(device)': \(sourcePath)"
        }
    }
}

public struct ProjectPathMappingStore {
    public init() {}

    public func load(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws -> ProjectPathMappingState {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ProjectPathMappingState()
        }
        let state = try Serialization.decoder().decode(
            ProjectPathMappingState.self,
            from: Data(contentsOf: url)
        )
        guard state.schemaVersion == 1 else {
            throw ProjectPathMappingError.unsupportedSchema(state.schemaVersion)
        }
        return state
    }

    public func save(
        _ state: ProjectPathMappingState,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        let url = stateURL(configuration: configuration, baseURL: baseURL)
        try SecureFileSystem.writePrivate(Serialization.encoder().encode(state), to: url)
    }

    @discardableResult
    public func set(
        device: String,
        sourcePath: String,
        destinationPath: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        updatedAt: Date = Date()
    ) throws -> ProjectPathMapping {
        let source = try Self.normalizeAbsolutePath(sourcePath)
        let destination = try Self.normalizeAbsolutePath(destinationPath)
        guard source != "/" else {
            throw ProjectPathMappingError.sourceCannotBeRoot
        }
        guard source != destination else {
            throw ProjectPathMappingError.sourceEqualsDestination(source)
        }

        let mapping = ProjectPathMapping(
            device: device,
            sourcePath: source,
            destinationPath: destination,
            updatedAt: updatedAt
        )
        var state = try load(configuration: configuration, baseURL: baseURL)
        state.mappings.removeAll {
            $0.device == device && $0.sourcePath == source
        }
        state.mappings.append(mapping)
        state.mappings.sort {
            if $0.device != $1.device { return $0.device < $1.device }
            return $0.sourcePath < $1.sourcePath
        }

        for candidate in state.mappings {
            _ = try Self.resolve(
                path: candidate.sourcePath,
                device: candidate.device,
                mappings: state.mappings
            )
        }
        try save(state, configuration: configuration, baseURL: baseURL)
        return mapping
    }

    public func remove(
        device: String,
        sourcePath: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) throws {
        let source = try Self.normalizeAbsolutePath(sourcePath)
        var state = try load(configuration: configuration, baseURL: baseURL)
        let originalCount = state.mappings.count
        state.mappings.removeAll {
            $0.device == device && $0.sourcePath == source
        }
        guard state.mappings.count != originalCount else {
            throw ProjectPathMappingError.mappingNotFound(device: device, sourcePath: source)
        }
        try save(state, configuration: configuration, baseURL: baseURL)
    }

    public func stateURL(
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("project-paths.json")
    }

    public static func resolve(
        path: String,
        device: String,
        mappings: [ProjectPathMapping]
    ) throws -> String {
        var resolved = try normalizeAbsolutePath(path)
        var appliedMappings = Set<String>()

        while let mapping = bestMapping(for: resolved, device: device, mappings: mappings) {
            let key = "\(mapping.device)\u{0}\(mapping.sourcePath)"
            guard appliedMappings.insert(key).inserted else {
                throw ProjectPathMappingError.mappingCycle
            }
            let relativePath = resolved == mapping.sourcePath
                ? ""
                : String(resolved.dropFirst(mapping.sourcePath.count + 1))
            resolved = relativePath.isEmpty
                ? mapping.destinationPath
                : URL(fileURLWithPath: mapping.destinationPath)
                    .appendingPathComponent(relativePath)
                    .standardizedFileURL.path
        }
        return resolved
    }

    public static func normalizeAbsolutePath(_ path: String) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard (expanded as NSString).isAbsolutePath else {
            throw ProjectPathMappingError.pathMustBeAbsolute(path)
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func bestMapping(
        for path: String,
        device: String,
        mappings: [ProjectPathMapping]
    ) -> ProjectPathMapping? {
        mappings
            .filter {
                $0.device == device && isSamePathOrDescendant(path, of: $0.sourcePath)
            }
            .max { $0.sourcePath.count < $1.sourcePath.count }
    }

    private static func isSamePathOrDescendant(_ path: String, of root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
}
