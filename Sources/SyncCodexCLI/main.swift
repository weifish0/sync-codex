import Darwin
import Foundation
import SyncCodexCore

do {
    try SyncCodexCommand.run(arguments: Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
