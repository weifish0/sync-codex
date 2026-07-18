import Foundation

public enum SessionScannerError: Error, CustomStringConvertible {
    case sessionsDirectoryMissing(String)
    case unreadableSession(String)

    public var description: String {
        switch self {
        case .sessionsDirectoryMissing(let path):
            return "Codex sessions directory does not exist: \(path)"
        case .unreadableSession(let path):
            return "could not read Codex session: \(path)"
        }
    }
}

public struct SessionScanReport: Codable, Equatable, Sendable {
    public var records: [ThreadRecord]
    public var parsedFiles: Int
    public var reusedFiles: Int
    public var removedFiles: Int

    public init(records: [ThreadRecord], parsedFiles: Int, reusedFiles: Int, removedFiles: Int) {
        self.records = records
        self.parsedFiles = parsedFiles
        self.reusedFiles = reusedFiles
        self.removedFiles = removedFiles
    }
}

private struct SessionScanCache: Codable {
    var schemaVersion: Int = 1
    var files: [String: SessionScanCacheEntry] = [:]
}

private struct SessionScanCacheEntry: Codable {
    var fileSize: Int
    var modificationTime: TimeInterval
    var archived: Bool
    var record: ThreadRecord?
}

public struct SessionScanner {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func scan(codexHome: URL, device: String) throws -> [ThreadRecord] {
        try scanIncremental(codexHome: codexHome, device: device, cacheURL: nil).records
    }

    public func scanIncremental(
        codexHome: URL,
        device: String,
        cacheURL: URL?
    ) throws -> SessionScanReport {
        let sessionsURL = codexHome.appendingPathComponent("sessions", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sessionsURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SessionScannerError.sessionsDirectoryMissing(sessionsURL.path)
        }

        var cache = loadCache(at: cacheURL)
        let oldPaths = Set(cache.files.keys)
        var nextFiles: [String: SessionScanCacheEntry] = [:]
        var records: [ThreadRecord] = []
        var parsedFiles = 0
        var reusedFiles = 0
        let archivedURL = codexHome.appendingPathComponent("archived_sessions", isDirectory: true)
        let roots: [(URL, Bool)] = [(sessionsURL, false)] + (
            fileManager.fileExists(atPath: archivedURL.path) ? [(archivedURL, true)] : []
        )

        for (root, archived) in roots {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
                let values = try fileURL.resourceValues(forKeys: [
                    .contentModificationDateKey, .fileSizeKey, .isRegularFileKey,
                ])
                guard values.isRegularFile == true else { continue }
                let size = values.fileSize ?? -1
                let modificationTime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                let path = fileURL.standardizedFileURL.path
                var record: ThreadRecord?
                if let cached = cache.files[path],
                   cached.fileSize == size,
                   cached.modificationTime == modificationTime,
                   cached.archived == archived {
                    record = cached.record
                    if record != nil { reusedFiles += 1 }
                } else {
                    record = try parseSession(fileURL, device: device, archived: archived)
                    parsedFiles += 1
                }
                if record != nil {
                    record?.device = device
                    record?.archived = archived
                    records.append(record!)
                }
                nextFiles[path] = SessionScanCacheEntry(
                    fileSize: size,
                    modificationTime: modificationTime,
                    archived: archived,
                    record: record
                )
            }
        }
        cache.files = nextFiles
        if let cacheURL {
            try SecureFileSystem.writePrivate(Serialization.encoder().encode(cache), to: cacheURL)
        }
        let sorted = records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
        return SessionScanReport(
            records: sorted,
            parsedFiles: parsedFiles,
            reusedFiles: reusedFiles,
            removedFiles: oldPaths.subtracting(nextFiles.keys).count
        )
    }

    private func parseSession(_ url: URL, device: String, archived: Bool) throws -> ThreadRecord? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw SessionScannerError.unreadableSession(url.path)
        }
        defer { try? handle.close() }

        var metadata: [String: Any]?
        var title: String?
        var pending = Data()

        while metadata == nil || title == nil {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty {
                if !pending.isEmpty {
                    inspectLine(pending, metadata: &metadata, title: &title)
                }
                break
            }
            pending.append(chunk)

            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                inspectLine(line, metadata: &metadata, title: &title)
                if metadata != nil, title != nil { break }
            }
        }

        guard let metadata else { return nil }
        let id = (metadata["id"] as? String) ?? (metadata["session_id"] as? String)
        guard let id else { return nil }

        let resourceValues = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let updatedAt = resourceValues?.contentModificationDate ?? Date.distantPast
        let timestamp = metadata["timestamp"] as? String
        let createdAt = timestamp.flatMap(ISO8601DateFormatter().date(from:)) ?? updatedAt
        let git = metadata["git"] as? [String: Any]

        return ThreadRecord(
            id: id,
            device: device,
            title: normalizedTitle(title) ?? "Untitled thread",
            cwd: metadata["cwd"] as? String ?? "",
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceFile: url.path,
            codexVersion: metadata["cli_version"] as? String,
            source: metadata["source"] as? String,
            gitBranch: git?["branch"] as? String,
            gitCommit: (git?["commit_hash"] as? String) ?? (git?["commit"] as? String),
            gitRepositoryURL: (git?["repository_url"] as? String) ?? (git?["remote_url"] as? String),
            archived: archived
        )
    }

    private func loadCache(at url: URL?) -> SessionScanCache {
        guard let url,
              let data = try? Data(contentsOf: url),
              let cache = try? Serialization.decoder().decode(SessionScanCache.self, from: data),
              cache.schemaVersion == 1 else {
            return SessionScanCache()
        }
        return cache
    }

    private func inspectLine(
        _ data: Data,
        metadata: inout [String: Any]?,
        title: inout String?
    ) {
        guard
            !data.isEmpty,
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = object["type"] as? String,
            let payload = object["payload"] as? [String: Any]
        else { return }

        if type == "session_meta", metadata == nil {
            metadata = payload
        } else if
            type == "event_msg",
            payload["type"] as? String == "user_message",
            title == nil,
            let message = payload["message"] as? String
        {
            title = message
        }
    }

    private func normalizedTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let singleLine = value
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        let limit = 96
        if singleLine.count <= limit { return singleLine }
        return String(singleLine.prefix(limit - 1)) + "…"
    }
}
