import Foundation

public enum CommandError: Error, CustomStringConvertible {
    case missingOptionValue(String)
    case unknownCommand(String)
    case unknownOption(String)

    public var description: String {
        switch self {
        case .missingOptionValue(let option):
            return "missing value for \(option)"
        case .unknownCommand(let command):
            return "unknown command: \(command)"
        case .unknownOption(let option):
            return "unknown option: \(option)"
        }
    }
}

public enum SyncCodexCommand {
    public static func run(arguments: [String]) throws {
        guard let command = arguments.first else {
            printHelp()
            return
        }

        switch command {
        case "help", "--help", "-h":
            printHelp()
        case "version", "--version":
            print("sync-codex \(SyncCodexVersion.current)")
        case "init":
            try initialize(Array(arguments.dropFirst()))
        case "scan":
            try scan(Array(arguments.dropFirst()))
        case "index":
            try index(Array(arguments.dropFirst()))
        case "threads":
            try threads(Array(arguments.dropFirst()))
        default:
            throw CommandError.unknownCommand(command)
        }
    }

    private static func initialize(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let force = parser.flag("--force")
        try parser.assertEmpty()
        let url = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().createDefault(at: url, force: force)
        print("Created \(url.path) with device '\(configuration.devices[0].name)'.")
    }

    private static func scan(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let codexHome = try parser.value(for: "--codex-home") ?? "~/.codex"
        let device = try parser.value(for: "--device") ?? "local"
        let json = parser.flag("--json")
        try parser.assertEmpty()

        let records = try SessionScanner().scan(
            codexHome: URL.expandedFileURL(path: codexHome),
            device: device
        )
        if json {
            print(String(data: try Serialization.encoder().encode(records), encoding: .utf8)!)
        } else {
            printThreads(records)
        }
    }

    private static func index(_ arguments: [String]) throws {
        guard arguments.first == "refresh" else {
            throw CommandError.unknownCommand("index \(arguments.first ?? "")")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        try parser.assertEmpty()
        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        let index = try ThreadIndexStore().refresh(
            configuration: configuration,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        print("Indexed \(index.threads.count) threads from \(configuration.devices.count) device(s).")
    }

    private static func threads(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let query = try parser.value(for: "--query")?.lowercased()
        let device = try parser.value(for: "--device")
        let json = parser.flag("--json")
        try parser.assertEmpty()

        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        var records = try ThreadIndexStore().load(
            configuration: configuration,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        ).threads
        if let device {
            records = records.filter { $0.device == device }
        }
        if let query {
            records = records.filter {
                $0.title.lowercased().contains(query)
                    || $0.cwd.lowercased().contains(query)
                    || $0.id.lowercased().contains(query)
            }
        }
        if json {
            print(String(data: try Serialization.encoder().encode(records), encoding: .utf8)!)
        } else {
            printThreads(records)
        }
    }

    private static func printThreads(_ records: [ThreadRecord]) {
        if records.isEmpty {
            print("No threads found.")
            return
        }
        let formatter = ISO8601DateFormatter()
        for record in records {
            print("\(record.id)  \(record.device)  \(formatter.string(from: record.updatedAt))")
            print("  \(record.title)")
            print("  \(record.cwd)\(record.gitBranch.map { " [\($0)]" } ?? "")")
        }
    }

    private static func printHelp() {
        print(
            """
            sync-codex \(SyncCodexVersion.current)

            Usage:
              sync-codex init [--config PATH] [--force]
              sync-codex scan [--codex-home PATH] [--device NAME] [--json]
              sync-codex index refresh [--config PATH]
              sync-codex threads [--config PATH] [--query TEXT] [--device NAME] [--json]
              sync-codex version
            """
        )
    }
}

private struct OptionParser {
    private var arguments: [String]

    init(_ arguments: [String]) {
        self.arguments = arguments
    }

    mutating func value(for option: String) throws -> String? {
        guard let index = arguments.firstIndex(of: option) else { return nil }
        let valueIndex = arguments.index(after: index)
        guard valueIndex < arguments.endIndex else {
            throw CommandError.missingOptionValue(option)
        }
        let value = arguments[valueIndex]
        arguments.remove(at: valueIndex)
        arguments.remove(at: index)
        return value
    }

    mutating func flag(_ option: String) -> Bool {
        guard let index = arguments.firstIndex(of: option) else { return false }
        arguments.remove(at: index)
        return true
    }

    func assertEmpty() throws {
        if let option = arguments.first {
            throw CommandError.unknownOption(option)
        }
    }
}

