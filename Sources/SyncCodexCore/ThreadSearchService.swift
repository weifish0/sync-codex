import Foundation

public struct ThreadSearchMatch: Codable, Equatable, Sendable, Identifiable {
    public var threadID: String
    public var device: String
    public var title: String
    public var cwd: String
    public var projectIdentity: String
    public var archived: Bool
    public var updatedAt: Date
    public var score: Int
    public var snippets: [String]

    public init(
        threadID: String,
        device: String,
        title: String,
        cwd: String,
        projectIdentity: String,
        archived: Bool,
        updatedAt: Date,
        score: Int,
        snippets: [String]
    ) {
        self.threadID = threadID
        self.device = device
        self.title = title
        self.cwd = cwd
        self.projectIdentity = projectIdentity
        self.archived = archived
        self.updatedAt = updatedAt
        self.score = score
        self.snippets = snippets
    }

    public var id: String { "\(device)\u{0}\(threadID)" }
}

public struct ThreadSearchIssue: Codable, Equatable, Sendable {
    public var device: String
    public var message: String

    public init(device: String, message: String) {
        self.device = device
        self.message = message
    }
}

public struct ThreadSearchReport: Codable, Equatable, Sendable {
    public var query: String
    public var matches: [ThreadSearchMatch]
    public var issues: [ThreadSearchIssue]

    public init(query: String, matches: [ThreadSearchMatch], issues: [ThreadSearchIssue] = []) {
        self.query = query
        self.matches = matches
        self.issues = issues
    }
}

public struct ThreadProjectGroup: Codable, Equatable, Sendable, Identifiable {
    public var projectIdentity: String
    public var devices: [String]
    public var activeThreads: Int
    public var archivedThreads: Int
    public var latestUpdatedAt: Date
    public var threads: [ThreadRecord]

    public init(
        projectIdentity: String,
        devices: [String],
        activeThreads: Int,
        archivedThreads: Int,
        latestUpdatedAt: Date,
        threads: [ThreadRecord]
    ) {
        self.projectIdentity = projectIdentity
        self.devices = devices
        self.activeThreads = activeThreads
        self.archivedThreads = archivedThreads
        self.latestUpdatedAt = latestUpdatedAt
        self.threads = threads
    }

    public var id: String { projectIdentity }
}

public enum ThreadSearchError: Error, CustomStringConvertible {
    case emptyQuery
    case unreadableSession(String)
    case invalidRemoteOutput(String)

    public var description: String {
        switch self {
        case .emptyQuery:
            return "thread search query cannot be empty"
        case .unreadableSession(let path):
            return "could not read thread text from \(path)"
        case .invalidRemoteOutput(let device):
            return "SSH device '\(device)' returned invalid thread search output"
        }
    }
}

private struct ThreadSearchCache: Codable {
    var schemaVersion: Int = 1
    var files: [String: ThreadSearchCacheEntry] = [:]
}

private struct ThreadSearchCacheEntry: Codable {
    var fileSize: Int
    var modificationTime: TimeInterval
    var messages: [String]
}

public struct ThreadFullTextIndexer {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func search(
        records: [ThreadRecord],
        query: String,
        cacheURL: URL,
        projectPathMappings: [ProjectPathMapping] = [],
        projectFilter: String? = nil
    ) throws -> [ThreadSearchMatch] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { throw ThreadSearchError.emptyQuery }
        var cache = loadCache(cacheURL)
        var nextFiles: [String: ThreadSearchCacheEntry] = [:]
        var matches: [ThreadSearchMatch] = []
        for record in records {
            let file = URL(fileURLWithPath: record.sourceFile).standardizedFileURL
            guard fileManager.isReadableFile(atPath: file.path) else {
                throw ThreadSearchError.unreadableSession(file.path)
            }
            let values = try file.resourceValues(forKeys: [
                .fileSizeKey, .contentModificationDateKey, .isRegularFileKey,
            ])
            guard values.isRegularFile == true else {
                throw ThreadSearchError.unreadableSession(file.path)
            }
            let size = values.fileSize ?? -1
            let modificationTime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let messages: [String]
            if let entry = cache.files[file.path],
               entry.fileSize == size,
               entry.modificationTime == modificationTime {
                messages = entry.messages
            } else {
                messages = try extractMessages(file)
            }
            nextFiles[file.path] = ThreadSearchCacheEntry(
                fileSize: size,
                modificationTime: modificationTime,
                messages: messages
            )
            let projectIdentity = projectIdentity(
                record,
                projectPathMappings: projectPathMappings
            )
            if let projectFilter,
               normalize(projectIdentity) != normalize(projectFilter) {
                continue
            }
            var score = occurrences(of: normalizedQuery, in: normalize(record.title)) * 10
            score += occurrences(of: normalizedQuery, in: normalize(record.cwd)) * 3
            var snippets: [String] = []
            for message in messages {
                let count = occurrences(of: normalizedQuery, in: normalize(message))
                guard count > 0 else { continue }
                score += count
                if snippets.count < 3, let snippet = snippet(message, query: normalizedQuery) {
                    snippets.append(snippet)
                }
            }
            guard score > 0 else { continue }
            if snippets.isEmpty { snippets = [record.title] }
            matches.append(ThreadSearchMatch(
                threadID: record.id,
                device: record.device,
                title: record.title,
                cwd: record.cwd,
                projectIdentity: projectIdentity,
                archived: record.isArchived,
                updatedAt: record.updatedAt,
                score: score,
                snippets: snippets
            ))
        }
        cache.files = nextFiles
        try SecureFileSystem.writePrivate(Serialization.encoder().encode(cache), to: cacheURL)
        return matches.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            if $0.device != $1.device { return $0.device < $1.device }
            return $0.threadID < $1.threadID
        }
    }

    private func extractMessages(_ url: URL) throws -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw ThreadSearchError.unreadableSession(url.path)
        }
        defer { try? handle.close() }
        var pending = Data()
        var messages: [String] = []
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty {
                if !pending.isEmpty { inspectLine(pending, messages: &messages) }
                break
            }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0a) {
                inspectLine(Data(pending[..<newline]), messages: &messages)
                pending.removeSubrange(...newline)
            }
        }
        return messages
    }

    private func inspectLine(_ data: Data, messages: inout [String]) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              let payload = object["payload"] as? [String: Any] else { return }
        if type == "event_msg",
           let eventType = payload["type"] as? String,
           eventType == "user_message" || eventType == "agent_message",
           let message = payload["message"] as? String {
            append(message, to: &messages)
            return
        }
        guard type == "response_item", payload["type"] as? String == "message" else { return }
        if let content = payload["content"] as? String { append(content, to: &messages) }
        if let parts = payload["content"] as? [[String: Any]] {
            for part in parts {
                guard let partType = part["type"] as? String,
                      partType == "input_text" || partType == "output_text",
                      let text = part["text"] as? String else { continue }
                append(text, to: &messages)
            }
        }
    }

    private func append(_ value: String, to messages: inout [String]) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { messages.append(text) }
    }

    private func projectIdentity(
        _ record: ThreadRecord,
        projectPathMappings: [ProjectPathMapping]
    ) -> String {
        if let remote = record.gitRepositoryURL,
           let identity = ProjectIdentity.normalizedRemoteURL(remote) {
            return identity
        }
        return (try? ProjectPathMappingStore.resolve(
            path: record.cwd,
            device: record.device,
            mappings: projectPathMappings
        )) ?? record.cwd
    }

    private func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func occurrences(of query: String, in text: String) -> Int {
        guard !query.isEmpty else { return 0 }
        var count = 0
        var range = text.startIndex..<text.endIndex
        while let found = text.range(of: query, options: [], range: range) {
            count += 1
            range = found.upperBound..<text.endIndex
        }
        return count
    }

    private func snippet(_ message: String, query: String) -> String? {
        let folded = normalize(message)
        guard let range = folded.range(of: query) else { return nil }
        let distance = folded.distance(from: folded.startIndex, to: range.lowerBound)
        let startOffset = max(0, distance - 60)
        let endOffset = min(message.count, distance + query.count + 100)
        let start = message.index(message.startIndex, offsetBy: min(startOffset, message.count))
        let end = message.index(message.startIndex, offsetBy: min(endOffset, message.count))
        let body = message[start..<end]
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return "\(startOffset > 0 ? "…" : "")\(body)\(endOffset < message.count ? "…" : "")"
    }

    private func loadCache(_ url: URL) -> ThreadSearchCache {
        guard let data = try? Data(contentsOf: url),
              let cache = try? Serialization.decoder().decode(ThreadSearchCache.self, from: data),
              cache.schemaVersion == 1 else { return ThreadSearchCache() }
        return cache
    }
}

public struct ThreadSearchService {
    private let indexer: ThreadFullTextIndexer
    private let processRunner: ProcessRunner
    private let sshExecutable: String

    public init(
        indexer: ThreadFullTextIndexer = ThreadFullTextIndexer(),
        processRunner: ProcessRunner = ProcessRunner(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.indexer = indexer
        self.processRunner = processRunner
        self.sshExecutable = sshExecutable
    }

    public func search(
        query: String,
        index: ThreadIndex,
        configuration: SyncCodexConfiguration,
        projectPathMappings: [ProjectPathMapping],
        baseURL: URL,
        deviceName: String? = nil,
        projectFilter: String? = nil,
        timeout: TimeInterval = 15
    ) throws -> ThreadSearchReport {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ThreadSearchError.emptyQuery
        }
        var matches: [ThreadSearchMatch] = []
        var issues: [ThreadSearchIssue] = []
        let devices = configuration.devices.filter { deviceName == nil || $0.name == deviceName }
        if let deviceName, devices.isEmpty { throw ResumeError.deviceNotFound(deviceName) }
        for device in devices {
            let records = index.threads.filter { $0.device == device.name }
            do {
                let deviceMatches: [ThreadSearchMatch]
                switch device.kind {
                case .local:
                    deviceMatches = try indexer.search(
                        records: records,
                        query: query,
                        cacheURL: cacheURL(device: device.name, configuration: configuration, baseURL: baseURL),
                        projectPathMappings: projectPathMappings,
                        projectFilter: projectFilter
                    )
                case .ssh:
                    deviceMatches = try searchRemote(
                        records: records,
                        query: query,
                        device: device,
                        projectFilter: projectFilter,
                        timeout: timeout
                    )
                }
                matches += deviceMatches
            } catch {
                issues.append(ThreadSearchIssue(device: device.name, message: String(describing: error)))
            }
        }
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        return ThreadSearchReport(query: query, matches: matches, issues: issues)
    }

    public func groups(
        index: ThreadIndex,
        projectPathMappings: [ProjectPathMapping],
        deviceName: String? = nil
    ) -> [ThreadProjectGroup] {
        let records = index.threads.filter { deviceName == nil || $0.device == deviceName }
        let grouped = Dictionary(grouping: records) { record in
            if let remote = record.gitRepositoryURL,
               let identity = ProjectIdentity.normalizedRemoteURL(remote) { return identity }
            return (try? ProjectPathMappingStore.resolve(
                path: record.cwd,
                device: record.device,
                mappings: projectPathMappings
            )) ?? record.cwd
        }
        return grouped.map { identity, threads in
            let sorted = threads.sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id < $1.id
            }
            return ThreadProjectGroup(
                projectIdentity: identity,
                devices: Array(Set(threads.map(\.device))).sorted(),
                activeThreads: threads.filter { !$0.isArchived }.count,
                archivedThreads: threads.filter(\.isArchived).count,
                latestUpdatedAt: sorted.first?.updatedAt ?? .distantPast,
                threads: sorted
            )
        }.sorted {
            if $0.latestUpdatedAt != $1.latestUpdatedAt { return $0.latestUpdatedAt > $1.latestUpdatedAt }
            return $0.projectIdentity < $1.projectIdentity
        }
    }

    private func searchRemote(
        records: [ThreadRecord],
        query: String,
        device: DeviceConfiguration,
        projectFilter: String?,
        timeout: TimeInterval
    ) throws -> [ThreadSearchMatch] {
        guard let host = device.host else { throw ConfigurationError.missingSSHHost(device.name) }
        var parts = [
            device.executable, "search-files",
            "--query", query,
            "--device", device.name,
            "--cache", remoteCachePath(device.codexHome),
            "--stdin", "--json",
        ]
        if let projectFilter { parts += ["--project", projectFilter] }
        let command = parts.map(ShellEscaping.quote).joined(separator: " ")
        let output = try processRunner.run(
            executable: sshExecutable,
            arguments: ["-o", "BatchMode=yes", host, command],
            input: try Serialization.encoder(pretty: false).encode(records),
            timeout: timeout
        ).stdout
        guard var result = try? Serialization.decoder().decode([ThreadSearchMatch].self, from: output) else {
            throw ThreadSearchError.invalidRemoteOutput(device.name)
        }
        let requestedIDs = Set(records.map(\.id))
        guard result.allSatisfy({ requestedIDs.contains($0.threadID) }) else {
            throw ThreadSearchError.invalidRemoteOutput(device.name)
        }
        for offset in result.indices { result[offset].device = device.name }
        return result
    }

    private func cacheURL(
        device: String,
        configuration: SyncCodexConfiguration,
        baseURL: URL
    ) -> URL {
        URL.expandedFileURL(path: configuration.stateDirectory, relativeTo: baseURL)
            .appendingPathComponent("search-cache", isDirectory: true)
            .appendingPathComponent("\(safeFileName(device)).json")
    }

    private func remoteCachePath(_ codexHome: String) -> String {
        let base = codexHome.hasSuffix("/") ? String(codexHome.dropLast()) : codexHome
        return "\(base)/.sync-codex/search-cache.json"
    }

    private func safeFileName(_ value: String) -> String {
        String(value.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
    }
}
