import Darwin
import Foundation

public enum HubStateLockError: Error, CustomStringConvertible {
    case locked(path: String, operation: String)
    case openFailed(path: String, message: String)

    public var description: String {
        switch self {
        case .locked(let path, let operation):
            return "Hub state is locked by another process while attempting '\(operation)': \(path)"
        case .openFailed(let path, let message):
            return "could not open Hub state lock \(path): \(message)"
        }
    }
}

public struct HubStateLock {
    public init() {}

    public func withLock<T>(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        operation: String,
        body: () throws -> T
    ) throws -> T {
        let directory = URL.expandedFileURL(
            path: configuration.stateDirectory,
            relativeTo: baseURL
        ).standardizedFileURL
        try SecureFileSystem.createPrivateDirectory(at: directory)
        let url = directory.appendingPathComponent("hub.lock")
        let descriptor = open(url.path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw HubStateLockError.openFailed(
                path: url.path,
                message: String(cString: strerror(errno))
            )
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw HubStateLockError.locked(path: url.path, operation: operation)
        }
        defer { flock(descriptor, LOCK_UN) }
        try SecureFileSystem.protectFile(at: url)
        return try body()
    }
}
