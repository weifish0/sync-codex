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
        case "agents":
            try agents(Array(arguments.dropFirst()))
        case "resume":
            try resume(Array(arguments.dropFirst()))
        case "doctor":
            try doctor(Array(arguments.dropFirst()))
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

    private static func agents(_ arguments: [String]) throws {
        guard let subcommand = arguments.first else {
            throw CommandError.unknownCommand("agents")
        }
        let remaining = Array(arguments.dropFirst())
        if subcommand == "file" {
            try agentFile(remaining)
            return
        }

        var parser = OptionParser(remaining)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let service = AgentSyncService()

        switch subcommand {
        case "status":
            try parser.assertEmpty()
            let rows = try service.snapshots(configuration: configuration, baseURL: baseURL)
            for (device, snapshot) in rows {
                let state = snapshot.exists ? String(snapshot.hash.prefix(12)) : "missing"
                print("\(device.name)\t\(state)\t\(snapshot.path)")
            }
        case "diff":
            let source = try parser.requiredValue(for: "--from")
            let target = try parser.requiredValue(for: "--to")
            try parser.assertEmpty()
            let output = try service.diff(
                from: source,
                to: target,
                configuration: configuration,
                baseURL: baseURL
            )
            print(output.isEmpty ? "AGENTS.md files are identical." : output, terminator: output.isEmpty ? "\n" : "")
        case "sync", "push", "pull":
            let source = try parser.requiredValue(for: "--from")
            let target = try parser.requiredValue(for: "--to")
            let force = parser.flag("--force")
            try parser.assertEmpty()
            let outcome = try service.sync(
                from: source,
                to: target,
                force: force,
                configuration: configuration,
                baseURL: baseURL
            )
            print("AGENTS.md \(outcome.kind.rawValue); hash \(outcome.hash.prefix(12)).")
            for backup in outcome.backups {
                print("Backup: \(backup)")
            }
        default:
            throw CommandError.unknownCommand("agents \(subcommand)")
        }
    }

    private static func agentFile(_ arguments: [String]) throws {
        guard let operation = arguments.first else {
            throw CommandError.unknownCommand("agents file")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let codexHome = try parser.value(for: "--codex-home") ?? "~/.codex"
        let json = parser.flag("--json")
        let useStdin = parser.flag("--stdin")
        try parser.assertEmpty()
        let home = URL.expandedFileURL(path: codexHome)
        let store = AgentFileStore()

        switch operation {
        case "read":
            let snapshot = try store.read(codexHome: home)
            if json {
                print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
            } else {
                print(snapshot.content, terminator: "")
            }
        case "write":
            guard useStdin else { throw CommandError.unknownOption("agents file write requires --stdin") }
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard let content = String(data: input, encoding: .utf8) else {
                throw AgentFileError.invalidUTF8("stdin")
            }
            let result = try store.write(content, codexHome: home)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("Wrote \(result.path)")
            }
        default:
            throw CommandError.unknownCommand("agents file \(operation)")
        }
    }

    private static func resume(_ arguments: [String]) throws {
        guard let threadID = arguments.first, !threadID.hasPrefix("-") else {
            throw CommandError.missingOptionValue("THREAD_ID")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let prompt = try parser.value(for: "--prompt")
        let dryRun = parser.flag("--dry-run")
        try parser.assertEmpty()

        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let index = try ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let service = ResumeService()
        let plan = try service.plan(
            threadID: threadID,
            prompt: prompt,
            index: index,
            configuration: configuration,
            baseURL: baseURL,
            validateLocalPath: !dryRun
        )
        if dryRun {
            print(plan.displayCommand)
        } else {
            try service.execute(plan)
        }
    }

    private static func doctor(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let json = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let index = try? ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let report = DoctorService().diagnose(
            configuration: configuration,
            baseURL: baseURL,
            index: index
        )
        if json {
            print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            return
        }
        print(report.healthy ? "Overall: healthy" : "Overall: attention required")
        for device in report.devices {
            print("\n\(device.device) [\(device.kind.rawValue)]")
            print("  Reachable: \(device.reachable ? "yes" : "no")")
            print("  Sessions: \(device.sessionsAvailable ? "yes" : "no")")
            print("  Codex: \(device.codexVersion ?? "unavailable")")
            print("  Scanner: \(device.scannerVersion ?? "unavailable")")
            for issue in device.issues {
                print("  Issue: \(issue)")
            }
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
              sync-codex agents status [--config PATH]
              sync-codex agents diff --from DEVICE --to DEVICE [--config PATH]
              sync-codex agents sync --from DEVICE --to DEVICE [--force] [--config PATH]
              sync-codex resume THREAD_ID [--prompt TEXT] [--dry-run] [--config PATH]
              sync-codex doctor [--json] [--config PATH]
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

    mutating func requiredValue(for option: String) throws -> String {
        guard let value = try value(for: option) else {
            throw CommandError.missingOptionValue(option)
        }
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
