import Foundation

enum SecureFileSystem {
    static func createPrivateDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        try createPrivateDirectory(at: url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try protectFile(at: url)
    }

    static func protectFile(at url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }
}

