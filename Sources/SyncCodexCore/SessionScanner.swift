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

public struct SessionScanner {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func scan(codexHome: URL, device: String) throws -> [ThreadRecord] {
        let sessionsURL = codexHome.appendingPathComponent("sessions", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sessionsURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SessionScannerError.sessionsDirectoryMissing(sessionsURL.path)
        }

        guard let enumerator = fileManager.enumerator(
            at: sessionsURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw SessionScannerError.sessionsDirectoryMissing(sessionsURL.path)
        }

        var records: [ThreadRecord] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
            guard let record = try parseSession(fileURL, device: device) else { continue }
            records.append(record)
        }

        return records.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
    }

    private func parseSession(_ url: URL, device: String) throws -> ThreadRecord? {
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
            gitBranch: git?["branch"] as? String
        )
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

