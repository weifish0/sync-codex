import CryptoKit
import Foundation

public struct DeviceStateMove: Codable, Equatable, Sendable {
    public var sourcePath: String
    public var destinationPath: String

    public init(sourcePath: String, destinationPath: String) {
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
    }
}

public struct DeviceStateFingerprint: Codable, Equatable, Sendable {
    public var path: String
    public var sha256: String

    public init(path: String, sha256: String) {
        self.path = path
        self.sha256 = sha256
    }
}

public struct DeviceRenamePlan: Codable, Equatable, Sendable {
    public var oldName: String
    public var newName: String
    public var configurationPath: String
    public var configurationSHA256: String
    public var affectedThreads: Int
    public var affectedProjectMappings: Int
    public var affectedHandoffRecords: Int
    public var affectedProfileAssignments: Int
    public var agentStateMoves: [DeviceStateMove]
    public var scanCacheMove: DeviceStateMove?
    public var searchCacheMove: DeviceStateMove?
    public var stateFingerprints: [DeviceStateFingerprint]
    public var backupDirectory: String
    public var blockers: [String]
    public var requiresConfirmation: Bool

    public init(
        oldName: String,
        newName: String,
        configurationPath: String,
        configurationSHA256: String,
        affectedThreads: Int,
        affectedProjectMappings: Int,
        affectedHandoffRecords: Int,
        affectedProfileAssignments: Int,
        agentStateMoves: [DeviceStateMove],
        scanCacheMove: DeviceStateMove?,
        searchCacheMove: DeviceStateMove?,
        stateFingerprints: [DeviceStateFingerprint],
        backupDirectory: String,
        blockers: [String],
        requiresConfirmation: Bool = true
    ) {
        self.oldName = oldName
        self.newName = newName
        self.configurationPath = configurationPath
        self.configurationSHA256 = configurationSHA256
        self.affectedThreads = affectedThreads
        self.affectedProjectMappings = affectedProjectMappings
        self.affectedHandoffRecords = affectedHandoffRecords
        self.affectedProfileAssignments = affectedProfileAssignments
        self.agentStateMoves = agentStateMoves
        self.scanCacheMove = scanCacheMove
        self.searchCacheMove = searchCacheMove
        self.stateFingerprints = stateFingerprints
        self.backupDirectory = backupDirectory
        self.blockers = blockers
        self.requiresConfirmation = requiresConfirmation
    }

    public var readyToApply: Bool { blockers.isEmpty }
}

public struct DeviceRenameBackupEntry: Codable, Equatable, Sendable {
    public var originalPath: String
    public var backupPath: String
    public var sha256: String
}

public struct DeviceRenameRecord: Codable, Equatable, Sendable {
    public var oldName: String
    public var newName: String
    public var completedAt: Date
    public var backupDirectory: String
    public var backups: [DeviceRenameBackupEntry]
}

public enum DeviceRenameError: Error, CustomStringConvertible {
    case invalidName(String)
    case sourceNotFound(String)
    case destinationExists(String)
    case confirmationRequired
    case planBlocked([String])
    case stalePlan

    public var description: String {
        switch self {
        case .invalidName(let name):
            return "invalid device name '\(name)'; use letters, numbers, '.', '_' or '-'"
        case .sourceNotFound(let name):
            return "device not found: \(name)"
        case .destinationExists(let name):
            return "device already exists: \(name)"
        case .confirmationRequired:
            return "device rename migrates Hub state; pass --apply --confirm after reviewing the plan"
        case .planBlocked(let blockers):
            return "device rename plan is blocked:\n- \(blockers.joined(separator: "\n- "))"
        case .stalePlan:
            return "Hub state changed after the device rename plan was created; generate a new plan"
        }
    }
}

public struct DeviceRenameService {
    private let fileManager: FileManager
    private let configurationStore: ConfigurationStore
    private let indexStore: ThreadIndexStore
    private let mappingStore: ProjectPathMappingStore
    private let handoffStore: ProjectHandoffRecordStore
    private let profileService: AgentProfileService
    private let stateLock: HubStateLock

    public init(
        fileManager: FileManager = .default,
        configurationStore: ConfigurationStore = ConfigurationStore(),
        indexStore: ThreadIndexStore = ThreadIndexStore(),
        mappingStore: ProjectPathMappingStore = ProjectPathMappingStore(),
        handoffStore: ProjectHandoffRecordStore = ProjectHandoffRecordStore(),
        profileService: AgentProfileService = AgentProfileService(),
        stateLock: HubStateLock = HubStateLock()
    ) {
        self.fileManager = fileManager
        self.configurationStore = configurationStore
        self.indexStore = indexStore
        self.mappingStore = mappingStore
        self.handoffStore = handoffStore
        self.profileService = profileService
        self.stateLock = stateLock
    }

    public func plan(
        oldName: String,
        newName: String,
        configurationURL: URL,
        baseURL: URL
    ) throws -> DeviceRenamePlan {
        try validateName(newName)
        let url = configurationURL.standardizedFileURL
        let data = try Data(contentsOf: url)
        let configuration = try configurationStore.load(from: url)
        guard configuration.devices.contains(where: { $0.name == oldName }) else {
            throw DeviceRenameError.sourceNotFound(oldName)
        }
        guard !configuration.devices.contains(where: { $0.name == newName }) else {
            throw DeviceRenameError.destinationExists(newName)
        }
        let stateDirectory = URL.expandedFileURL(
            path: configuration.stateDirectory,
            relativeTo: baseURL
        ).standardizedFileURL
        let index = try? indexStore.load(configuration: configuration, baseURL: baseURL)
        let mappings = try? mappingStore.load(configuration: configuration, baseURL: baseURL)
        let handoffs = (try? handoffStore.list(configuration: configuration, baseURL: baseURL)) ?? []
        let profileState = try profileService.load(configuration: configuration, baseURL: baseURL)
        let affectedProfileAssignments = profileState.assignments.filter { $0.device == oldName }
        var moves: [DeviceStateMove] = []
        var blockers: [String] = []
        if !affectedProfileAssignments.isEmpty,
           profileState.assignments.contains(where: { $0.device == newName }) {
            blockers.append("destination AGENTS profile assignment already exists for device '\(newName)'")
        }
        for other in configuration.devices where other.name != oldName {
            for suffix in ["base.md", "conflict.md"] {
                let source = stateDirectory.appendingPathComponent("agents/\(pairID(oldName, other.name)).\(suffix)")
                guard fileManager.fileExists(atPath: source.path) else { continue }
                let destination = stateDirectory.appendingPathComponent("agents/\(pairID(newName, other.name)).\(suffix)")
                if fileManager.fileExists(atPath: destination.path) {
                    blockers.append("destination AGENTS state already exists: \(destination.path)")
                }
                moves.append(DeviceStateMove(sourcePath: source.path, destinationPath: destination.path))
            }
        }
        let oldCache = stateDirectory.appendingPathComponent("scan-cache/\(safeFileName(oldName)).json")
        let newCache = stateDirectory.appendingPathComponent("scan-cache/\(safeFileName(newName)).json")
        let cacheMove: DeviceStateMove?
        if fileManager.fileExists(atPath: oldCache.path) {
            if fileManager.fileExists(atPath: newCache.path) {
                blockers.append("destination scan cache already exists: \(newCache.path)")
            }
            cacheMove = DeviceStateMove(sourcePath: oldCache.path, destinationPath: newCache.path)
        } else {
            cacheMove = nil
        }
        let oldSearchCache = stateDirectory.appendingPathComponent("search-cache/\(safeFileName(oldName)).json")
        let newSearchCache = stateDirectory.appendingPathComponent("search-cache/\(safeFileName(newName)).json")
        let searchCacheMove: DeviceStateMove?
        if fileManager.fileExists(atPath: oldSearchCache.path) {
            if fileManager.fileExists(atPath: newSearchCache.path) {
                blockers.append("destination search cache already exists: \(newSearchCache.path)")
            }
            searchCacheMove = DeviceStateMove(
                sourcePath: oldSearchCache.path,
                destinationPath: newSearchCache.path
            )
        } else {
            searchCacheMove = nil
        }
        let digest = sha256(data)
        let backupDirectory = stateDirectory
            .appendingPathComponent("device-renames", isDirectory: true)
            .appendingPathComponent("\(safeFileName(oldName))-to-\(safeFileName(newName))-\(digest.prefix(12))")
        if fileManager.fileExists(atPath: backupDirectory.path) {
            blockers.append("rename backup directory already exists: \(backupDirectory.path)")
        }
        var fingerprintURLs: [URL] = []
        let indexURL = indexStore.indexURL(configuration: configuration, baseURL: baseURL)
        let mappingURL = mappingStore.stateURL(configuration: configuration, baseURL: baseURL)
        if fileManager.fileExists(atPath: indexURL.path) { fingerprintURLs.append(indexURL) }
        if fileManager.fileExists(atPath: mappingURL.path) { fingerprintURLs.append(mappingURL) }
        fingerprintURLs += handoffs.filter {
            $0.sourceDevice == oldName || $0.targetDevice == oldName
        }.map { handoffStore.recordURL($0.handoffID, configuration: configuration, baseURL: baseURL) }
        fingerprintURLs += moves.map { URL(fileURLWithPath: $0.sourcePath) }
        if let cacheMove { fingerprintURLs.append(URL(fileURLWithPath: cacheMove.sourcePath)) }
        if let searchCacheMove {
            fingerprintURLs.append(URL(fileURLWithPath: searchCacheMove.sourcePath))
        }
        let profileURL = profileService.stateURL(configuration: configuration, baseURL: baseURL)
        if !affectedProfileAssignments.isEmpty { fingerprintURLs.append(profileURL) }
        let fingerprints = try Array(Set(fingerprintURLs.map(\.standardizedFileURL)))
            .sorted { $0.path < $1.path }
            .map { file in
                DeviceStateFingerprint(path: file.path, sha256: sha256(try Data(contentsOf: file)))
            }
        return DeviceRenamePlan(
            oldName: oldName,
            newName: newName,
            configurationPath: url.path,
            configurationSHA256: digest,
            affectedThreads: index?.threads.filter { $0.device == oldName }.count ?? 0,
            affectedProjectMappings: mappings?.mappings.filter { $0.device == oldName }.count ?? 0,
            affectedHandoffRecords: handoffs.filter {
                $0.sourceDevice == oldName || $0.targetDevice == oldName
            }.count,
            affectedProfileAssignments: affectedProfileAssignments.count,
            agentStateMoves: moves.sorted { $0.sourcePath < $1.sourcePath },
            scanCacheMove: cacheMove,
            searchCacheMove: searchCacheMove,
            stateFingerprints: fingerprints,
            backupDirectory: backupDirectory.path,
            blockers: blockers
        )
    }

    public func apply(
        _ plan: DeviceRenamePlan,
        configurationURL: URL,
        baseURL: URL,
        confirmed: Bool
    ) throws -> DeviceRenameRecord {
        let configuration = try configurationStore.load(from: configurationURL)
        return try stateLock.withLock(
            configuration: configuration,
            baseURL: baseURL,
            operation: "device rename"
        ) {
            try applyUnlocked(
                plan,
                configurationURL: configurationURL,
                baseURL: baseURL,
                confirmed: confirmed
            )
        }
    }

    private func applyUnlocked(
        _ plan: DeviceRenamePlan,
        configurationURL: URL,
        baseURL: URL,
        confirmed: Bool
    ) throws -> DeviceRenameRecord {
        guard confirmed else { throw DeviceRenameError.confirmationRequired }
        guard plan.readyToApply else { throw DeviceRenameError.planBlocked(plan.blockers) }
        let current = try self.plan(
            oldName: plan.oldName,
            newName: plan.newName,
            configurationURL: configurationURL,
            baseURL: baseURL
        )
        guard current == plan else { throw DeviceRenameError.stalePlan }

        let configurationURL = configurationURL.standardizedFileURL
        var configuration = try configurationStore.load(from: configurationURL)
        let indexURL = indexStore.indexURL(configuration: configuration, baseURL: baseURL)
        let mappingURL = mappingStore.stateURL(configuration: configuration, baseURL: baseURL)
        let handoffRecords = try handoffStore.list(configuration: configuration, baseURL: baseURL)
            .filter { $0.sourceDevice == plan.oldName || $0.targetDevice == plan.oldName }
        let profileURL = profileService.stateURL(configuration: configuration, baseURL: baseURL)
        var profileState = try profileService.load(configuration: configuration, baseURL: baseURL)
        var files = [configurationURL]
        if fileManager.fileExists(atPath: indexURL.path) { files.append(indexURL) }
        if fileManager.fileExists(atPath: mappingURL.path) { files.append(mappingURL) }
        files += handoffRecords.map {
            handoffStore.recordURL($0.handoffID, configuration: configuration, baseURL: baseURL)
        }
        if profileState.assignments.contains(where: { $0.device == plan.oldName }) {
            files.append(profileURL)
        }
        files += plan.agentStateMoves.map { URL(fileURLWithPath: $0.sourcePath) }
        if let move = plan.scanCacheMove { files.append(URL(fileURLWithPath: move.sourcePath)) }
        if let move = plan.searchCacheMove { files.append(URL(fileURLWithPath: move.sourcePath)) }
        let backups = try createBackups(files: files, directory: URL(fileURLWithPath: plan.backupDirectory))
        let moves = plan.agentStateMoves
            + [plan.scanCacheMove, plan.searchCacheMove].compactMap({ $0 })

        do {
            if fileManager.fileExists(atPath: indexURL.path) {
                var index = try indexStore.load(configuration: configuration, baseURL: baseURL)
                for offset in index.threads.indices where index.threads[offset].device == plan.oldName {
                    index.threads[offset].device = plan.newName
                }
                try indexStore.save(index, configuration: configuration, baseURL: baseURL)
            }
            if fileManager.fileExists(atPath: mappingURL.path) {
                var state = try mappingStore.load(configuration: configuration, baseURL: baseURL)
                for offset in state.mappings.indices where state.mappings[offset].device == plan.oldName {
                    state.mappings[offset].device = plan.newName
                }
                try mappingStore.save(state, configuration: configuration, baseURL: baseURL)
            }
            for var record in handoffRecords {
                if record.sourceDevice == plan.oldName { record.sourceDevice = plan.newName }
                if record.targetDevice == plan.oldName { record.targetDevice = plan.newName }
                try handoffStore.save(record, configuration: configuration, baseURL: baseURL)
            }
            for offset in profileState.assignments.indices
                where profileState.assignments[offset].device == plan.oldName {
                profileState.assignments[offset].device = plan.newName
            }
            if plan.affectedProfileAssignments > 0 {
                profileState.assignments.sort { $0.device < $1.device }
                try profileService.save(
                    profileState,
                    configuration: configuration,
                    baseURL: baseURL
                )
            }
            for move in moves {
                let source = URL(fileURLWithPath: move.sourcePath)
                let destination = URL(fileURLWithPath: move.destinationPath)
                try SecureFileSystem.createPrivateDirectory(at: destination.deletingLastPathComponent())
                try fileManager.moveItem(at: source, to: destination)
                try SecureFileSystem.protectFile(at: destination)
            }
            guard let deviceIndex = configuration.devices.firstIndex(where: { $0.name == plan.oldName }) else {
                throw DeviceRenameError.stalePlan
            }
            configuration.devices[deviceIndex].name = plan.newName
            try configurationStore.write(configuration, to: configurationURL)
            let record = DeviceRenameRecord(
                oldName: plan.oldName,
                newName: plan.newName,
                completedAt: Date(),
                backupDirectory: plan.backupDirectory,
                backups: backups
            )
            try SecureFileSystem.writePrivate(
                Serialization.encoder().encode(record),
                to: URL(fileURLWithPath: plan.backupDirectory).appendingPathComponent("record.json")
            )
            return record
        } catch {
            rollback(backups: backups, moves: moves)
            throw error
        }
    }

    private func createBackups(files: [URL], directory: URL) throws -> [DeviceRenameBackupEntry] {
        try SecureFileSystem.createPrivateDirectory(at: directory)
        var entries: [DeviceRenameBackupEntry] = []
        for (offset, file) in Array(Set(files.map(\.standardizedFileURL))).sorted(by: { $0.path < $1.path }).enumerated() {
            let data = try Data(contentsOf: file)
            let name = String(format: "%03d-%@", offset, file.lastPathComponent)
            let backup = directory.appendingPathComponent(name)
            try SecureFileSystem.writePrivate(data, to: backup)
            entries.append(DeviceRenameBackupEntry(
                originalPath: file.path,
                backupPath: backup.path,
                sha256: sha256(data)
            ))
        }
        try SecureFileSystem.writePrivate(
            Serialization.encoder().encode(entries),
            to: directory.appendingPathComponent("manifest.json")
        )
        return entries
    }

    private func rollback(backups: [DeviceRenameBackupEntry], moves: [DeviceStateMove]) {
        for move in moves {
            let destination = URL(fileURLWithPath: move.destinationPath)
            if fileManager.fileExists(atPath: destination.path) {
                try? fileManager.removeItem(at: destination)
            }
        }
        for backup in backups {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: backup.backupPath)) else { continue }
            try? SecureFileSystem.writePrivate(data, to: URL(fileURLWithPath: backup.originalPath))
        }
    }

    private func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", name.allSatisfy({
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-"
        }) else { throw DeviceRenameError.invalidName(name) }
    }

    private func pairID(_ first: String, _ second: String) -> String {
        let key = [first, second].sorted().joined(separator: "\u{0}")
        return String(ContentHash.sha256(key).prefix(16))
    }

    private func safeFileName(_ value: String) -> String {
        String(value.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        })
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
