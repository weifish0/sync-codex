import Foundation

public enum CommandError: Error, CustomStringConvertible {
    case missingOptionValue(String)
    case invalidOptionValue(option: String, value: String)
    case unknownCommand(String)
    case unknownOption(String)

    public var description: String {
        switch self {
        case .missingOptionValue(let option):
            return "missing value for \(option)"
        case .invalidOptionValue(let option, let value):
            return "invalid value for \(option): \(value)"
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
        case "config":
            try config(Array(arguments.dropFirst()))
        case "scan":
            try scan(Array(arguments.dropFirst()))
        case "search-files":
            try searchFiles(Array(arguments.dropFirst()))
        case "index":
            try index(Array(arguments.dropFirst()))
        case "threads":
            try threads(Array(arguments.dropFirst()))
        case "projects":
            try projects(Array(arguments.dropFirst()))
        case "devices":
            try devices(Array(arguments.dropFirst()))
        case "agents":
            try agents(Array(arguments.dropFirst()))
        case "resume":
            try resume(Array(arguments.dropFirst()))
        case "handoff":
            try handoff(Array(arguments.dropFirst()))
        case "doctor":
            try doctor(Array(arguments.dropFirst()))
        case "daemon":
            try daemon(Array(arguments.dropFirst()))
        case "dashboard":
            try dashboard(Array(arguments.dropFirst()))
        case "notifications":
            try notifications(Array(arguments.dropFirst()))
        case "pairing":
            try pairing(Array(arguments.dropFirst()))
        default:
            throw CommandError.unknownCommand(command)
        }

        if command != "notifications" {
            emitLifecycleNotificationIfConfigured(arguments: arguments)
        }
    }

    public static func recordFailure(arguments: [String], error: Error) {
        guard arguments.first != "notifications" else { return }
        guard let context = notificationContext(arguments: arguments) else { return }
        _ = try? NotificationService().emitAutomatic(
            kind: .error,
            title: "sync-codex error",
            message: "A sync-codex operation failed. Review the command output for details.",
            source: "cli.\(arguments.first ?? "unknown")",
            configuration: context.configuration,
            baseURL: context.baseURL
        )
    }

    private static func emitLifecycleNotificationIfConfigured(arguments: [String]) {
        guard let context = notificationContext(arguments: arguments) else { return }
        let kind: NotificationEventKind
        let title: String
        let message: String
        if arguments.contains("--apply") {
            kind = .completed
            title = "sync-codex completed"
            message = "A confirmed sync-codex operation completed successfully."
        } else if operationPresentsApprovalPlan(arguments) {
            kind = .approvalRequired
            title = "sync-codex needs approval"
            message = "A sync-codex dry-run plan is ready for review and confirmation."
        } else {
            return
        }
        _ = try? NotificationService().emitAutomatic(
            kind: kind,
            title: title,
            message: message,
            source: "cli.\(arguments.first ?? "unknown")",
            configuration: context.configuration,
            baseURL: context.baseURL
        )
    }

    private static func notificationContext(
        arguments: [String]
    ) -> (configuration: SyncCodexConfiguration, baseURL: URL)? {
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let path: String
        if let index = arguments.firstIndex(of: "--config"),
           arguments.indices.contains(index + 1) {
            path = arguments[index + 1]
        } else {
            path = ConfigurationStore.defaultPath
        }
        guard let configuration = try? ConfigurationStore().load(
            from: URL.expandedFileURL(path: path, relativeTo: baseURL)
        ) else { return nil }
        return (configuration, baseURL)
    }

    private static func operationPresentsApprovalPlan(_ arguments: [String]) -> Bool {
        guard arguments.count >= 2 else { return false }
        return switch (arguments[0], arguments[1]) {
        case ("config", "upgrade"),
             ("projects", "sync"),
             ("devices", "rename"),
             ("daemon", "install"),
             ("daemon", "uninstall"),
             ("pairing", "create"),
             ("pairing", "revoke"),
             ("pairing", "serve"):
            true
        case ("agents", "backups"):
            arguments.count >= 3 && ["restore", "prune"].contains(arguments[2])
        case ("agents", "profiles"):
            arguments.count >= 3 && ["set", "assign", "activate"].contains(arguments[2])
        case ("handoff", _):
            !["list", "show"].contains(arguments[1])
        default:
            false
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

    private static func config(_ arguments: [String]) throws {
        guard let operation = arguments.first, operation == "status" || operation == "upgrade" else {
            throw CommandError.unknownCommand("config \(arguments.first ?? "")")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if operation == "status", apply || confirm {
            throw CommandError.unknownOption("config status does not accept --apply or --confirm")
        }
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        let url = URL.expandedFileURL(path: configPath)
        let service = ConfigurationMigrationService()
        let plan = try service.plan(configurationURL: url)
        guard operation == "upgrade", apply else {
            if json {
                print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
            } else {
                printConfigurationUpgradePlan(plan)
            }
            return
        }
        let configuration = try service.apply(plan, configurationURL: url, confirmed: confirm)
        if json {
            print(String(data: try Serialization.encoder().encode(configuration), encoding: .utf8)!)
        } else if plan.upgradeRequired {
            print("Upgraded configuration schema \(plan.fromSchemaVersion) -> \(configuration.schemaVersion).")
            if let backup = plan.backupPath { print("Backup: \(backup)") }
        } else {
            print("Configuration is already at schema \(configuration.schemaVersion).")
        }
    }

    private static func scan(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let codexHome = try parser.value(for: "--codex-home") ?? "~/.codex"
        let device = try parser.value(for: "--device") ?? "local"
        let cache = try parser.value(for: "--cache")
        let stats = parser.flag("--stats")
        let json = parser.flag("--json")
        try parser.assertEmpty()

        let report = try SessionScanner().scanIncremental(
            codexHome: URL.expandedFileURL(path: codexHome),
            device: device,
            cacheURL: cache.map { URL.expandedFileURL(path: $0) }
        )
        if stats {
            if json {
                print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            } else {
                print("Threads: \(report.records.count)")
                print("Parsed files: \(report.parsedFiles)")
                print("Reused files: \(report.reusedFiles)")
                print("Removed files: \(report.removedFiles)")
            }
            return
        }
        let records = report.records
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
        let timeoutValue = try parser.value(for: "--timeout") ?? "15"
        guard let timeout = TimeInterval(timeoutValue), timeout > 0 else {
            throw CommandError.invalidOptionValue(option: "--timeout", value: timeoutValue)
        }
        let json = parser.flag("--json")
        try parser.assertEmpty()
        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        let report = try ThreadIndexStore().refreshReport(
            configuration: configuration,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            timeout: timeout
        )
        if json {
            print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            return
        }
        print("Indexed \(report.index.threads.count) threads; refreshed \(report.refreshedDevices.count)/\(configuration.devices.count) device(s).")
        for issue in report.issues {
            print("Issue (\(issue.device)): \(issue.message); preserved \(issue.preservedThreads) thread(s).")
        }
    }

    private static func threads(_ arguments: [String]) throws {
        if arguments.first == "search" {
            try threadSearch(Array(arguments.dropFirst()))
            return
        }
        if arguments.first == "groups" {
            try threadGroups(Array(arguments.dropFirst()))
            return
        }
        var parser = OptionParser(arguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let query = try parser.value(for: "--query")?.lowercased()
        let device = try parser.value(for: "--device")
        let archivedOnly = parser.flag("--archived")
        let activeOnly = parser.flag("--active")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if archivedOnly, activeOnly {
            throw CommandError.unknownOption("--archived and --active are mutually exclusive")
        }

        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let mappings = try ProjectPathMappingStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        var records = try ThreadIndexStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).threads
        if let device {
            records = records.filter { $0.device == device }
        }
        if archivedOnly { records = records.filter(\.isArchived) }
        if activeOnly { records = records.filter { !$0.isArchived } }
        if let query {
            records = records.filter {
                let resolvedCwd = try? ProjectPathMappingStore.resolve(
                    path: $0.cwd,
                    device: $0.device,
                    mappings: mappings
                )
                return $0.title.lowercased().contains(query)
                    || $0.cwd.lowercased().contains(query)
                    || resolvedCwd?.lowercased().contains(query) == true
                    || $0.id.lowercased().contains(query)
            }
        }
        if json {
            print(String(data: try Serialization.encoder().encode(records), encoding: .utf8)!)
        } else {
            printThreads(records, projectPathMappings: mappings)
        }
    }

    private static func threadSearch(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let query = try parser.requiredValue(for: "--query")
        let device = try parser.value(for: "--device")
        let project = try parser.value(for: "--project")
        let timeoutValue = try parser.value(for: "--timeout") ?? "15"
        guard let timeout = TimeInterval(timeoutValue), timeout > 0 else {
            throw CommandError.invalidOptionValue(option: "--timeout", value: timeoutValue)
        }
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let json = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(from: URL.expandedFileURL(path: configPath))
        let index = try ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let mappings = try ProjectPathMappingStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        let report = try ThreadSearchService().search(
            query: query,
            index: index,
            configuration: configuration,
            projectPathMappings: mappings,
            baseURL: baseURL,
            deviceName: device,
            projectFilter: project,
            timeout: timeout
        )
        if json {
            print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            return
        }
        if report.matches.isEmpty { print("No full-text thread matches.") }
        for match in report.matches {
            print("\(match.threadID)  \(match.device)  score \(match.score)\(match.archived ? "  [archived]" : "")")
            print("  \(match.title)")
            print("  project: \(match.projectIdentity)")
            for snippet in match.snippets { print("  > \(snippet)") }
        }
        for issue in report.issues { print("Issue (\(issue.device)): \(issue.message)") }
    }

    private static func threadGroups(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let device = try parser.value(for: "--device")
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let json = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(from: URL.expandedFileURL(path: configPath))
        if let device, !configuration.devices.contains(where: { $0.name == device }) {
            throw ResumeError.deviceNotFound(device)
        }
        let index = try ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let mappings = try ProjectPathMappingStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        let groups = ThreadSearchService().groups(
            index: index,
            projectPathMappings: mappings,
            deviceName: device
        )
        if json {
            print(String(data: try Serialization.encoder().encode(groups), encoding: .utf8)!)
        } else if groups.isEmpty {
            print("No thread project groups.")
        } else {
            for group in groups {
                print("\(group.projectIdentity)  active \(group.activeThreads), archived \(group.archivedThreads)")
                print("  devices: \(group.devices.joined(separator: ", "))")
                for thread in group.threads.prefix(3) {
                    print("  \(thread.id)  \(thread.title)")
                }
            }
        }
    }

    private static func searchFiles(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let query = try parser.requiredValue(for: "--query")
        let device = try parser.requiredValue(for: "--device")
        let cache = try parser.requiredValue(for: "--cache")
        let project = try parser.value(for: "--project")
        let useStdin = parser.flag("--stdin")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        guard useStdin else { throw CommandError.unknownOption("search-files requires --stdin") }
        let records = try Serialization.decoder().decode(
            [ThreadRecord].self,
            from: FileHandle.standardInput.readDataToEndOfFile()
        )
        let matches = try ThreadFullTextIndexer().search(
            records: records.map { record in
                var value = record
                value.device = device
                return value
            },
            query: query,
            cacheURL: URL.expandedFileURL(path: cache),
            projectFilter: project
        )
        print(String(data: try Serialization.encoder().encode(matches), encoding: .utf8)!)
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
        if subcommand == "backup-file" {
            try agentBackupFile(remaining)
            return
        }
        if subcommand == "backups" {
            try agentBackups(remaining)
            return
        }
        if subcommand == "profiles" {
            try agentProfiles(remaining)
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

    private static func agentProfiles(_ arguments: [String]) throws {
        guard let operation = arguments.first else {
            throw CommandError.unknownCommand("agents profiles")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let service = AgentProfileService()
        switch operation {
        case "list":
            let json = parser.flag("--json")
            try parser.assertEmpty()
            let state = try service.load(configuration: configuration, baseURL: baseURL)
            if json {
                print(String(data: try Serialization.encoder().encode(state), encoding: .utf8)!)
            } else if state.profiles.isEmpty {
                print("No AGENTS profiles configured.")
            } else {
                for profile in state.profiles {
                    let assigned = state.assignments.filter { $0.profile == profile.name }
                    print("\(profile.name)  hash \(ContentHash.sha256(profile.content).prefix(12))")
                    if assigned.isEmpty {
                        print("  devices: none")
                    } else {
                        for assignment in assigned {
                            print("  \(assignment.device)\(assignment.overlay == nil ? "" : " + overlay")")
                        }
                    }
                }
            }
        case "set":
            let name = try parser.requiredValue(for: "--name")
            let file = try parser.requiredValue(for: "--file")
            let apply = parser.flag("--apply")
            let confirm = parser.flag("--confirm")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
            let content = try String(
                contentsOf: URL.expandedFileURL(path: file, relativeTo: baseURL),
                encoding: .utf8
            )
            let plan = try service.setProfilePlan(
                name: name,
                content: content,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply, plan.hasChanges else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printAgentProfileMutationPlan(plan)
                }
                return
            }
            let state = try service.apply(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(state), encoding: .utf8)!)
            } else {
                print("Saved AGENTS profile '\(plan.profile)'.")
            }
        case "assign":
            let device = try parser.requiredValue(for: "--device")
            let profile = try parser.requiredValue(for: "--profile")
            let overlayFile = try parser.value(for: "--overlay-file")
            let apply = parser.flag("--apply")
            let confirm = parser.flag("--confirm")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
            let overlay = try overlayFile.map {
                try String(
                    contentsOf: URL.expandedFileURL(path: $0, relativeTo: baseURL),
                    encoding: .utf8
                )
            }
            let plan = try service.assignPlan(
                profile: profile,
                device: device,
                overlay: overlay,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply, plan.hasChanges else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printAgentProfileMutationPlan(plan)
                }
                return
            }
            let state = try service.apply(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(state), encoding: .utf8)!)
            } else {
                print("Assigned AGENTS profile '\(plan.profile)' to '\(device)'.")
            }
        case "render":
            let device = try parser.requiredValue(for: "--device")
            try parser.assertEmpty()
            print(
                try service.renderedContent(
                    device: device,
                    configuration: configuration,
                    baseURL: baseURL
                ),
                terminator: ""
            )
        case "activate":
            let device = try parser.requiredValue(for: "--device")
            let apply = parser.flag("--apply")
            let confirm = parser.flag("--confirm")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
            let plan = try service.activationPlan(
                device: device,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply, plan.hasChanges else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printAgentProfileActivationPlan(plan)
                }
                return
            }
            let result = try service.activate(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("Activated AGENTS profile '\(result.profile)' on '\(result.device)'; hash \(result.hash.prefix(12)).")
                if let backup = result.backupPath { print("Backup: \(backup)") }
            }
        default:
            throw CommandError.unknownCommand("agents profiles \(operation)")
        }
    }

    private static func projects(_ arguments: [String]) throws {
        guard let subcommand = arguments.first else {
            throw CommandError.unknownCommand("projects")
        }
        if subcommand == "scan" {
            try projectScan(Array(arguments.dropFirst()))
            return
        }
        if subcommand == "clone-preflight" || subcommand == "clone-apply" {
            try projectCloneOperation(
                Array(arguments.dropFirst()),
                apply: subcommand == "clone-apply"
            )
            return
        }
        if subcommand == "fast-forward-preflight" || subcommand == "fast-forward-apply" {
            try projectFastForwardOperation(
                Array(arguments.dropFirst()),
                apply: subcommand == "fast-forward-apply"
            )
            return
        }
        if subcommand == "commit-check" {
            try projectCommitCheck(Array(arguments.dropFirst()))
            return
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let configURL = URL.expandedFileURL(path: configPath)
        let configuration = try ConfigurationStore().load(from: configURL)
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let store = ProjectPathMappingStore()

        switch subcommand {
        case "sync":
            let project = try parser.requiredValue(for: "--project")
            let sourceDevice = try parser.requiredValue(for: "--from")
            let targetDevice = try parser.requiredValue(for: "--to")
            let destination = try parser.value(for: "--destination")
            let apply = parser.flag("--apply")
            let confirm = parser.flag("--confirm")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            let index = try ThreadIndexStore().load(
                configuration: configuration,
                baseURL: baseURL
            )
            let mappings = try store.load(
                configuration: configuration,
                baseURL: baseURL
            ).mappings
            let report = ProjectStatusService().report(
                configuration: configuration,
                index: index,
                projectPathMappings: mappings,
                baseURL: baseURL
            )
            var plan = try ProjectSyncPlanner().plan(
                project: project,
                sourceDevice: sourceDevice,
                targetDevice: targetDevice,
                requestedDestination: destination,
                configuration: configuration,
                report: report
            )
            let executor = ProjectSyncExecutor()
            plan = try executor.prepare(plan, configuration: configuration, baseURL: baseURL)
            if !apply || plan.action == .noChanges {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printProjectSyncPlan(plan, dryRun: !apply)
                }
                return
            }
            let snapshot = try executor.apply(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
            } else {
                let operation = plan.action == .clone ? "Cloned" : "Fast-forwarded"
                print("\(operation) and verified \(snapshot.identity) on \(snapshot.device):")
                print("  \(snapshot.path)")
                print("  \(snapshot.branch ?? "detached") @ \(snapshot.head ?? "no HEAD")")
            }
        case "status":
            let requestedDevice = try parser.value(for: "--device")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            if let requestedDevice,
               !configuration.devices.contains(where: { $0.name == requestedDevice }) {
                throw ResumeError.deviceNotFound(requestedDevice)
            }
            let index = try ThreadIndexStore().load(
                configuration: configuration,
                baseURL: baseURL
            )
            let mappings = try store.load(
                configuration: configuration,
                baseURL: baseURL
            ).mappings
            let report = ProjectStatusService().report(
                configuration: configuration,
                index: index,
                projectPathMappings: mappings,
                baseURL: baseURL,
                deviceName: requestedDevice
            )
            if json {
                print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            } else {
                printProjectStatus(report)
            }
        case "relocate":
            let source = try parser.requiredValue(for: "--from")
            let destination = try parser.requiredValue(for: "--to")
            let requestedDevice = try parser.value(for: "--device")
            try parser.assertEmpty()
            let device = try selectedProjectDevice(requestedDevice, configuration: configuration)
            let normalizedDestination = try ProjectPathMappingStore.normalizeAbsolutePath(destination)
            if device.kind == .local {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(
                    atPath: normalizedDestination,
                    isDirectory: &isDirectory
                ), isDirectory.boolValue else {
                    throw ProjectPathMappingError.destinationDirectoryMissing(normalizedDestination)
                }
            }
            let mapping = try store.set(
                device: device.name,
                sourcePath: source,
                destinationPath: normalizedDestination,
                configuration: configuration,
                baseURL: baseURL
            )
            print("Mapped project path on \(device.name):")
            print("  \(mapping.sourcePath)")
            print("  -> \(mapping.destinationPath)")
        case "list":
            let requestedDevice = try parser.value(for: "--device")
            let json = parser.flag("--json")
            try parser.assertEmpty()
            var mappings = try store.load(
                configuration: configuration,
                baseURL: baseURL
            ).mappings
            if let requestedDevice {
                _ = try selectedProjectDevice(requestedDevice, configuration: configuration)
                mappings = mappings.filter { $0.device == requestedDevice }
            }
            if json {
                print(String(data: try Serialization.encoder().encode(mappings), encoding: .utf8)!)
            } else if mappings.isEmpty {
                print("No project path mappings.")
            } else {
                for mapping in mappings {
                    print("\(mapping.device)  \(mapping.sourcePath)")
                    print("  -> \(mapping.destinationPath)")
                }
            }
        case "remove":
            let source = try parser.requiredValue(for: "--from")
            let requestedDevice = try parser.value(for: "--device")
            try parser.assertEmpty()
            let device = try selectedProjectDevice(requestedDevice, configuration: configuration)
            try store.remove(
                device: device.name,
                sourcePath: source,
                configuration: configuration,
                baseURL: baseURL
            )
            print("Removed project path mapping on \(device.name).")
        default:
            throw CommandError.unknownCommand("projects \(subcommand)")
        }
    }

    private static func devices(_ arguments: [String]) throws {
        guard arguments.first == "rename" else {
            throw CommandError.unknownCommand("devices \(arguments.first ?? "")")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let oldName = try parser.requiredValue(for: "--from")
        let newName = try parser.requiredValue(for: "--to")
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configurationURL = URL.expandedFileURL(path: configPath)
        let service = DeviceRenameService()
        let plan = try service.plan(
            oldName: oldName,
            newName: newName,
            configurationURL: configurationURL,
            baseURL: baseURL
        )
        guard apply else {
            if json {
                print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
            } else {
                printDeviceRenamePlan(plan)
            }
            return
        }
        let record = try service.apply(
            plan,
            configurationURL: configurationURL,
            baseURL: baseURL,
            confirmed: confirm
        )
        if json {
            print(String(data: try Serialization.encoder().encode(record), encoding: .utf8)!)
        } else {
            print("Renamed device \(record.oldName) -> \(record.newName).")
            print("Backup: \(record.backupDirectory)")
            print("Backed up \(record.backups.count) state file(s).")
        }
    }

    private static func projectScan(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let device = try parser.requiredValue(for: "--device")
        let threadDirectories = try parser.values(for: "--cwd")
        let projectRoots = try parser.values(for: "--root")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let snapshot = ProjectDiscoveryService().discover(
            device: device,
            threadDirectories: threadDirectories,
            projectRoots: projectRoots,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
    }

    private static func projectCloneOperation(_ arguments: [String], apply: Bool) throws {
        var parser = OptionParser(arguments)
        let device = try parser.requiredValue(for: "--device")
        let remoteURL = try parser.requiredValue(for: "--remote")
        let destinationPath = try parser.requiredValue(for: "--destination")
        let branch = try parser.requiredValue(for: "--branch")
        let expectedHead = try parser.requiredValue(for: "--expected-head")
        let confirm = parser.flag("--confirm")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let service = ProjectCloneService()
        if apply {
            let snapshot = try service.apply(
                remoteURL: remoteURL,
                destinationPath: destinationPath,
                branch: branch,
                expectedHead: expectedHead,
                device: device,
                baseURL: baseURL,
                confirmed: confirm
            )
            print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
        } else {
            let preflight = try service.preflight(
                remoteURL: remoteURL,
                destinationPath: destinationPath,
                branch: branch,
                expectedHead: expectedHead,
                baseURL: baseURL
            )
            print(String(data: try Serialization.encoder().encode(preflight), encoding: .utf8)!)
        }
    }

    private static func projectFastForwardOperation(_ arguments: [String], apply: Bool) throws {
        var parser = OptionParser(arguments)
        let device = try parser.requiredValue(for: "--device")
        let project = try parser.requiredValue(for: "--project")
        let repositoryPath = try parser.requiredValue(for: "--repository")
        let remoteURL = try parser.requiredValue(for: "--remote")
        let branch = try parser.requiredValue(for: "--branch")
        let currentHead = try parser.requiredValue(for: "--current-head")
        let expectedHead = try parser.requiredValue(for: "--expected-head")
        let confirm = parser.flag("--confirm")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let service = ProjectFastForwardService()
        if apply {
            let snapshot = try service.apply(
                repositoryPath: repositoryPath,
                expectedIdentity: project,
                remoteURL: remoteURL,
                branch: branch,
                currentHead: currentHead,
                expectedHead: expectedHead,
                device: device,
                baseURL: baseURL,
                confirmed: confirm
            )
            print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
        } else {
            let preflight = try service.preflight(
                repositoryPath: repositoryPath,
                expectedIdentity: project,
                remoteURL: remoteURL,
                branch: branch,
                currentHead: currentHead,
                expectedHead: expectedHead,
                device: device,
                baseURL: baseURL
            )
            print(String(data: try Serialization.encoder().encode(preflight), encoding: .utf8)!)
        }
    }

    private static func projectCommitCheck(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let device = try parser.requiredValue(for: "--device")
        let repositoryPath = try parser.requiredValue(for: "--repository")
        let commit = try parser.requiredValue(for: "--commit")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let result = ProjectCommitAvailabilityService().checkLocal(
            device: device,
            repositoryPath: repositoryPath,
            commit: commit,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
    }

    private static func selectedProjectDevice(
        _ requestedName: String?,
        configuration: SyncCodexConfiguration
    ) throws -> DeviceConfiguration {
        if let requestedName {
            guard let device = configuration.devices.first(where: { $0.name == requestedName }) else {
                throw ResumeError.deviceNotFound(requestedName)
            }
            return device
        }
        let localDevices = configuration.devices.filter { $0.kind == .local }
        if localDevices.count == 1, let device = localDevices.first {
            return device
        }
        if configuration.devices.count == 1, let device = configuration.devices.first {
            return device
        }
        throw CommandError.missingOptionValue("--device")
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

    private static func agentBackups(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw CommandError.unknownCommand("agents backups") }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let deviceName = try parser.requiredValue(for: "--device")
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let backupName = try parser.value(for: "--backup")
        let keepValue = try parser.value(for: "--keep")
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(from: URL.expandedFileURL(path: configPath))
        guard let device = configuration.devices.first(where: { $0.name == deviceName }) else {
            throw AgentFileError.unknownDevice(deviceName)
        }
        let service = AgentBackupService()
        switch operation {
        case "list":
            guard backupName == nil, keepValue == nil, !apply else {
                throw CommandError.unknownOption("agents backups list accepts only --device, --json and --config")
            }
            let backups = try service.list(device: device, baseURL: baseURL)
            if json {
                print(String(data: try Serialization.encoder().encode(backups), encoding: .utf8)!)
            } else if backups.isEmpty {
                print("No AGENTS backups on \(device.name).")
            } else {
                let formatter = ISO8601DateFormatter()
                for backup in backups {
                    print("\(backup.name)  \(backup.size) bytes  \(formatter.string(from: backup.modifiedAt))")
                    print("  sha256 \(backup.sha256)")
                }
            }
        case "restore":
            guard let backupName else { throw CommandError.missingOptionValue("--backup") }
            guard keepValue == nil else { throw CommandError.unknownOption("--keep") }
            let plan = try service.restorePlan(
                backupName: backupName,
                device: device,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    print("Restore \(plan.backup.name) on \(plan.device)")
                    print("  backup sha256: \(plan.backup.sha256)")
                    print("  current sha256: \(plan.currentSHA256 ?? "missing")")
                    print("Dry run only. Re-run with --apply --confirm.")
                }
                return
            }
            let result = try service.restore(plan, device: device, baseURL: baseURL, confirmed: confirm)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("Restored \(result.restored.name) to \(result.write.path).")
                if let backup = result.write.backupPath { print("Previous current file backup: \(backup)") }
            }
        case "prune":
            guard backupName == nil else { throw CommandError.unknownOption("--backup") }
            guard let keepValue, let keep = Int(keepValue), keep >= 0 else {
                throw CommandError.invalidOptionValue(option: "--keep", value: keepValue ?? "missing")
            }
            let plan = try service.prunePlan(keep: keep, device: device, baseURL: baseURL)
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    print("Keep \(plan.retained.count), delete \(plan.deletions.count) backup(s) on \(device.name).")
                    for backup in plan.deletions { print("  delete \(backup.name)  \(backup.sha256)") }
                    print("Dry run only. Re-run with --apply --confirm.")
                }
                return
            }
            let result = try service.prune(plan, device: device, baseURL: baseURL, confirmed: confirm)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("Deleted \(result.deletedNames.count) backup(s) on \(result.device).")
            }
        default:
            throw CommandError.unknownCommand("agents backups \(operation)")
        }
    }

    private static func agentBackupFile(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw CommandError.unknownCommand("agents backup-file") }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let device = try parser.requiredValue(for: "--device")
        let codexHome = try parser.requiredValue(for: "--codex-home")
        let backup = try parser.value(for: "--backup")
        let keepValue = try parser.value(for: "--keep")
        let encodedPlan = try parser.value(for: "--plan")
        let confirm = parser.flag("--confirm")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let home = URL.expandedFileURL(path: codexHome)
        let store = AgentBackupStore()
        let output: Data
        switch operation {
        case "list":
            output = try Serialization.encoder().encode(store.list(codexHome: home, device: device))
        case "restore-plan":
            guard let backup else { throw CommandError.missingOptionValue("--backup") }
            output = try Serialization.encoder().encode(
                store.restorePlan(backupName: backup, codexHome: home, device: device)
            )
        case "restore":
            let plan: AgentBackupRestorePlan = try decodeBase64Plan(encodedPlan, option: "--plan")
            output = try Serialization.encoder().encode(store.restore(plan, codexHome: home, confirmed: confirm))
        case "prune-plan":
            guard let keepValue, let keep = Int(keepValue) else {
                throw CommandError.invalidOptionValue(option: "--keep", value: keepValue ?? "missing")
            }
            output = try Serialization.encoder().encode(
                store.prunePlan(keep: keep, codexHome: home, device: device)
            )
        case "prune":
            let plan: AgentBackupPrunePlan = try decodeBase64Plan(encodedPlan, option: "--plan")
            output = try Serialization.encoder().encode(store.prune(plan, codexHome: home, confirmed: confirm))
        default:
            throw CommandError.unknownCommand("agents backup-file \(operation)")
        }
        print(String(data: output, encoding: .utf8)!)
    }

    private static func decodeBase64Plan<T: Decodable>(
        _ encoded: String?,
        option: String
    ) throws -> T {
        guard let encoded else { throw CommandError.missingOptionValue(option) }
        guard let data = Data(base64Encoded: encoded),
              let value = try? Serialization.decoder().decode(T.self, from: data) else {
            throw CommandError.invalidOptionValue(option: option, value: "invalid base64 plan")
        }
        return value
    }

    private static func resume(_ arguments: [String]) throws {
        guard let threadID = arguments.first, !threadID.hasPrefix("-") else {
            throw CommandError.missingOptionValue("THREAD_ID")
        }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let prompt = try parser.value(for: "--prompt")
        let targetDevice = try parser.value(for: "--on")
        let projectSource = try parser.value(for: "--project-from")
        let projectDestination = try parser.value(for: "--destination")
        let dryRun = parser.flag("--dry-run")
        let checkOnly = parser.flag("--check")
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if apply, checkOnly || json {
            throw CommandError.unknownOption("--apply cannot be combined with --check or --json")
        }
        if apply, projectSource == nil {
            throw CommandError.unknownOption("resume --apply requires --project-from DEVICE")
        }
        if projectDestination != nil, projectSource == nil {
            throw CommandError.unknownOption("resume --destination requires --project-from DEVICE")
        }

        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let index = try ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let mappings = try ProjectPathMappingStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        let threadMatches = index.threads.filter { $0.id == threadID }
        guard let indexedThread = threadMatches.first else { throw ResumeError.threadNotFound(threadID) }
        guard threadMatches.count == 1 else { throw ResumeError.duplicateThread(threadID) }
        let statusService = ProjectStatusService()
        let statusDevices = Set([targetDevice ?? indexedThread.device, projectSource].compactMap { $0 })
        var deviceSnapshots: [ProjectDeviceSnapshot] = []
        for device in statusDevices.sorted() {
            deviceSnapshots.append(contentsOf: statusService.report(
                configuration: configuration,
                index: index,
                projectPathMappings: mappings,
                baseURL: baseURL,
                deviceName: device
            ).devices)
        }
        var projectStatus = ProjectStatusReport(
            devices: deviceSnapshots,
            comparisons: statusService.comparisons(for: deviceSnapshots)
        )
        let readinessService = ResumeReadinessService()
        var readiness = try readinessService.evaluate(
            threadID: threadID,
            targetDevice: targetDevice,
            index: index,
            configuration: configuration,
            projectPathMappings: mappings,
            projectStatus: projectStatus,
            baseURL: baseURL
        )

        if readiness.state == .missingProject, let projectSource {
            guard let project = readiness.projectIdentity else {
                throw ResumeError.notReady(
                    issues: readiness.issues + ["thread metadata has no canonical project identity for cloning"],
                    alternative: readiness.owningHostAlternative
                )
            }
            let destination = projectDestination ?? readiness.resolvedWorkingDirectory
            var syncPlan = try ProjectSyncPlanner().plan(
                project: project,
                sourceDevice: projectSource,
                targetDevice: readiness.targetDevice,
                requestedDestination: destination,
                configuration: configuration,
                report: projectStatus
            )
            let executor = ProjectSyncExecutor()
            syncPlan = try executor.prepare(
                syncPlan,
                configuration: configuration,
                baseURL: baseURL
            )
            if !apply {
                let preparation = CloneAndResumePlan(readiness: readiness, projectSync: syncPlan)
                if json {
                    print(String(data: try Serialization.encoder().encode(preparation), encoding: .utf8)!)
                } else {
                    printResumeReadiness(readiness)
                    print("\nProject preparation:")
                    printProjectSyncPlan(syncPlan, dryRun: true)
                    print("Resume will run only after clone verification and a second readiness check.")
                }
                return
            }
            _ = try executor.apply(
                syncPlan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            deviceSnapshots = []
            for device in statusDevices.sorted() {
                deviceSnapshots.append(contentsOf: statusService.report(
                    configuration: configuration,
                    index: index,
                    projectPathMappings: mappings,
                    baseURL: baseURL,
                    deviceName: device
                ).devices)
            }
            projectStatus = ProjectStatusReport(
                devices: deviceSnapshots,
                comparisons: statusService.comparisons(for: deviceSnapshots)
            )
            readiness = try readinessService.evaluate(
                threadID: threadID,
                targetDevice: targetDevice,
                index: index,
                configuration: configuration,
                projectPathMappings: mappings,
                projectStatus: projectStatus,
                baseURL: baseURL
            )
        }

        if checkOnly || json {
            if json {
                print(String(data: try Serialization.encoder().encode(readiness), encoding: .utf8)!)
            } else {
                printResumeReadiness(readiness)
            }
            return
        }
        guard readiness.ready else {
            var issues = readiness.issues
            if readiness.state == .missingProject, projectSource == nil {
                issues.append("re-run with --project-from DEVICE to create a clone-and-resume plan")
            }
            throw ResumeError.notReady(
                issues: issues,
                alternative: readiness.owningHostAlternative
            )
        }
        let service = ResumeService()
        let plan = try service.plan(
            threadID: threadID,
            prompt: prompt,
            index: index,
            configuration: configuration,
            baseURL: baseURL,
            projectPathMappings: mappings,
            validateLocalPath: !dryRun
        )
        if dryRun {
            print(plan.displayCommand)
        } else {
            try service.execute(plan)
        }
    }

    private static func handoff(_ arguments: [String]) throws {
        guard let operation = arguments.first else {
            throw CommandError.missingOptionValue("THREAD_ID")
        }
        let remaining = Array(arguments.dropFirst())
        switch operation {
        case "bundle-create":
            try handoffBundleCreate(remaining)
        case "bundle-apply":
            try handoffBundleApply(remaining)
        case "thread-export":
            try handoffThreadExport(remaining)
        case "thread-fork":
            try handoffThreadFork(remaining)
        case "list", "show":
            try handoffRecords(operation: operation, arguments: remaining)
        default:
            try handoffProject(threadID: operation, arguments: remaining)
        }
    }

    private static func handoffProject(threadID: String, arguments: [String]) throws {
        guard !threadID.hasPrefix("-") else { throw CommandError.missingOptionValue("THREAD_ID") }
        var parser = OptionParser(arguments)
        let target = try parser.requiredValue(for: "--to")
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }

        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(from: URL.expandedFileURL(path: configPath))
        let index = try ThreadIndexStore().load(configuration: configuration, baseURL: baseURL)
        let matches = index.threads.filter { $0.id == threadID }
        guard let thread = matches.first else { throw ResumeError.threadNotFound(threadID) }
        guard matches.count == 1 else { throw ResumeError.duplicateThread(threadID) }
        let mappings = try ProjectPathMappingStore().load(
            configuration: configuration,
            baseURL: baseURL
        ).mappings
        let statusService = ProjectStatusService()
        var snapshots: [ProjectDeviceSnapshot] = []
        for device in Set([thread.device, target]).sorted() {
            snapshots += statusService.report(
                configuration: configuration,
                index: index,
                projectPathMappings: mappings,
                baseURL: baseURL,
                deviceName: device
            ).devices
        }
        let report = ProjectStatusReport(
            devices: snapshots,
            comparisons: statusService.comparisons(for: snapshots)
        )
        let plan = try ProjectHandoffPlanner().plan(
            threadID: threadID,
            targetDevice: target,
            index: index,
            configuration: configuration,
            projectStatus: report
        )
        guard apply else {
            if json {
                print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
            } else {
                printProjectHandoffPlan(plan)
            }
            return
        }
        let record = try ProjectHandoffExecutor().apply(
            plan,
            configuration: configuration,
            baseURL: baseURL,
            confirmed: confirm
        )
        if json {
            print(String(data: try Serialization.encoder().encode(record), encoding: .utf8)!)
        } else {
            printProjectHandoffRecord(record)
        }
    }

    private static func handoffRecords(operation: String, arguments: [String]) throws {
        var recordID: String?
        var remaining = arguments
        if operation == "show" {
            guard let first = remaining.first, !first.hasPrefix("-") else {
                throw CommandError.missingOptionValue("HANDOFF_ID")
            }
            recordID = first
            remaining.removeFirst()
        }
        var parser = OptionParser(remaining)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let json = parser.flag("--json")
        try parser.assertEmpty()
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(from: URL.expandedFileURL(path: configPath))
        let store = ProjectHandoffRecordStore()
        if let recordID {
            let record = try store.load(recordID, configuration: configuration, baseURL: baseURL)
            if json {
                print(String(data: try Serialization.encoder().encode(record), encoding: .utf8)!)
            } else {
                printProjectHandoffRecord(record)
            }
            return
        }
        let records = try store.list(configuration: configuration, baseURL: baseURL)
        if json {
            print(String(data: try Serialization.encoder().encode(records), encoding: .utf8)!)
        } else if records.isEmpty {
            print("No project handoffs.")
        } else {
            for record in records { printProjectHandoffRecord(record) }
        }
    }

    private static func handoffBundleCreate(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let repository = try parser.requiredValue(for: "--repository")
        let branch = try parser.requiredValue(for: "--branch")
        let upstream = try parser.requiredValue(for: "--upstream")
        let expectedHead = try parser.requiredValue(for: "--expected-head")
        let prerequisiteHead = try parser.requiredValue(for: "--prerequisite-head")
        let requiredCommit = try parser.requiredValue(for: "--required-commit")
        try parser.assertEmpty()
        let artifact = try GitBundleHandoffService().create(
            repositoryPath: repository,
            branch: branch,
            upstream: upstream,
            expectedHead: expectedHead,
            prerequisiteHead: prerequisiteHead,
            requiredCommit: requiredCommit,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        FileHandle.standardOutput.write(artifact.data)
    }

    private static func handoffBundleApply(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let repository = try parser.requiredValue(for: "--repository")
        let device = try parser.requiredValue(for: "--device")
        let project = try parser.requiredValue(for: "--project")
        let sourceBranch = try parser.requiredValue(for: "--source-branch")
        let sourceHead = try parser.requiredValue(for: "--source-head")
        let prerequisiteHead = try parser.requiredValue(for: "--prerequisite-head")
        let targetHead = try parser.requiredValue(for: "--target-head")
        let requiredCommit = try parser.requiredValue(for: "--required-commit")
        let handoffRef = try parser.requiredValue(for: "--handoff-ref")
        let handoffBranch = try parser.requiredValue(for: "--handoff-branch")
        let sha256 = try parser.requiredValue(for: "--sha256")
        let confirm = parser.flag("--confirm")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let result = try GitBundleHandoffService().apply(
            bundleData: FileHandle.standardInput.readDataToEndOfFile(),
            repositoryPath: repository,
            device: device,
            expectedIdentity: project,
            sourceBranch: sourceBranch,
            expectedSourceHead: sourceHead,
            prerequisiteHead: prerequisiteHead,
            targetOriginalHead: targetHead,
            requiredCommit: requiredCommit,
            handoffRef: handoffRef,
            handoffBranch: handoffBranch,
            expectedSHA256: sha256,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            confirmed: confirm
        )
        print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
    }

    private static func handoffThreadExport(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let sourceFile = try parser.requiredValue(for: "--source-file")
        try parser.assertEmpty()
        let local = DeviceConfiguration(name: "local", kind: .local)
        let data = try ThreadRolloutTransferService().export(
            sourceFile: sourceFile,
            from: local,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        FileHandle.standardOutput.write(data)
    }

    private static func handoffThreadFork(_ arguments: [String]) throws {
        var parser = OptionParser(arguments)
        let device = try parser.requiredValue(for: "--device")
        let sourceThread = try parser.requiredValue(for: "--source-thread")
        let cwd = try parser.requiredValue(for: "--cwd")
        let codexHome = try parser.requiredValue(for: "--codex-home")
        let codex = try parser.value(for: "--codex")
        let skipPersistedCheck = parser.flag("--skip-persisted-check")
        _ = parser.flag("--json")
        try parser.assertEmpty()
        let result = try CodexThreadForkService().forkLocal(
            rolloutData: FileHandle.standardInput.readDataToEndOfFile(),
            sourceThreadID: sourceThread,
            targetDevice: DeviceConfiguration(
                name: device,
                kind: .local,
                codexHome: codexHome,
                codexExecutable: codex
            ),
            workingDirectory: cwd,
            baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            verifyPersistedSession: !skipPersistedCheck
        )
        print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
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

    private static func daemon(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw CommandError.unknownCommand("daemon") }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let intervalValue = try parser.value(for: "--interval") ?? "300"
        let timeoutValue = try parser.value(for: "--timeout") ?? "15"
        guard let interval = TimeInterval(intervalValue), interval > 0 else {
            throw CommandError.invalidOptionValue(option: "--interval", value: intervalValue)
        }
        guard let timeout = TimeInterval(timeoutValue), timeout > 0 else {
            throw CommandError.invalidOptionValue(option: "--timeout", value: timeoutValue)
        }
        let executableOption = try parser.value(for: "--executable")
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let load = parser.flag("--load")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configurationURL = URL.expandedFileURL(path: configPath).standardizedFileURL
        let configuration = try ConfigurationStore().load(from: configurationURL)
        let service = DaemonService()
        switch operation {
        case "once":
            guard !apply, !confirm, !load, executableOption == nil else {
                throw CommandError.unknownOption("daemon once does not accept install options")
            }
            let status = try service.runOnce(
                configuration: configuration,
                baseURL: baseURL,
                timeout: timeout
            )
            printDaemonStatus(status, json: json)
        case "run":
            guard !apply, !confirm, !load, !json, executableOption == nil else {
                throw CommandError.unknownOption("daemon run accepts only --interval, --timeout and --config")
            }
            try service.run(
                configuration: configuration,
                baseURL: baseURL,
                interval: interval,
                timeout: timeout
            )
        case "status":
            guard !apply, !confirm, !load, executableOption == nil else {
                throw CommandError.unknownOption("daemon status accepts only --json and --config")
            }
            printDaemonStatus(
                try service.loadStatus(configuration: configuration, baseURL: baseURL),
                json: json
            )
        case "install":
            let executable: URL
            if let executableOption {
                executable = URL.expandedFileURL(path: executableOption, relativeTo: baseURL).standardizedFileURL
            } else {
                executable = URL.expandedFileURL(
                    path: CommandLine.arguments[0],
                    relativeTo: baseURL
                ).standardizedFileURL
            }
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw CommandError.invalidOptionValue(option: "--executable", value: executable.path)
            }
            let launchAgent = LaunchAgentService()
            let plan = try launchAgent.installPlan(
                executablePath: executable.path,
                configurationPath: configurationURL.path,
                interval: interval,
                timeout: timeout,
                stateDirectory: configuration.stateDirectory,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printLaunchAgentPlan(plan)
                }
                return
            }
            let result = try launchAgent.applyInstall(plan, confirmed: confirm, load: load)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("LaunchAgent \(result.action.rawValue): \(result.plistPath)")
                print("Loaded: \(result.loaded ? "yes" : "no")")
                if let backup = result.backupPath { print("Backup: \(backup)") }
            }
        case "uninstall":
            guard executableOption == nil, !load else {
                throw CommandError.unknownOption("daemon uninstall does not accept --executable or --load")
            }
            let launchAgent = LaunchAgentService()
            let plan = try launchAgent.uninstallPlan(
                stateDirectory: configuration.stateDirectory,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printLaunchAgentPlan(plan)
                }
                return
            }
            let result = try launchAgent.applyUninstall(plan, confirmed: confirm)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("LaunchAgent removed: \(result.plistPath)")
                if let backup = result.backupPath { print("Backup: \(backup)") }
            }
        default:
            throw CommandError.unknownCommand("daemon \(operation)")
        }
    }

    private static func dashboard(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw CommandError.unknownCommand("dashboard") }
        var parser = OptionParser(Array(arguments.dropFirst()))
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let portOption = try parser.value(for: "--port")
        let timeoutValue = try parser.value(for: "--timeout") ?? "15"
        let json = parser.flag("--json")
        try parser.assertEmpty()
        guard let timeout = TimeInterval(timeoutValue), timeout > 0 else {
            throw CommandError.invalidOptionValue(option: "--timeout", value: timeoutValue)
        }
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        switch operation {
        case "snapshot":
            guard portOption == nil else {
                throw CommandError.unknownOption("dashboard snapshot does not accept --port")
            }
            let snapshot = try DashboardService().snapshot(
                configuration: configuration,
                baseURL: baseURL
            )
            if json {
                print(String(data: try Serialization.encoder().encode(snapshot), encoding: .utf8)!)
            } else {
                print(snapshot.healthy ? "Hub is healthy" : "Hub needs attention")
                print("Indexed threads: \(snapshot.indexedThreads)")
                print("Devices/projects: \(snapshot.devices.count) / \(snapshot.projects.count)")
                print("Recent handoffs: \(snapshot.recentHandoffs.count)")
                for issue in snapshot.issues { print("Issue: \(issue)") }
            }
        case "serve":
            guard !json else { throw CommandError.unknownOption("dashboard serve does not accept --json") }
            let portValue = portOption ?? "8420"
            guard let port = Int(portValue), (1...65_535).contains(port) else {
                throw CommandError.invalidOptionValue(option: "--port", value: portValue)
            }
            let application = try DashboardHTTPApplication(
                configuration: configuration,
                baseURL: baseURL,
                timeout: timeout
            )
            try DashboardHTTPServer(application: application).serve(port: port)
        default:
            throw CommandError.unknownCommand("dashboard \(operation)")
        }
    }

    private static func notifications(_ arguments: [String]) throws {
        guard let operation = arguments.first else {
            throw CommandError.unknownCommand("notifications")
        }
        var optionArguments = Array(arguments.dropFirst())
        let retryID: String?
        if operation == "retry", let first = optionArguments.first, !first.hasPrefix("--") {
            retryID = first
            optionArguments.removeFirst()
        } else {
            retryID = nil
        }
        var parser = OptionParser(optionArguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let server = try parser.value(for: "--server")
        let topic = try parser.value(for: "--topic")
        let tokenFile = try parser.value(for: "--token-file")
        let eventsValue = try parser.value(for: "--events")
        let kindValue = try parser.value(for: "--kind")
        let timeoutValue = try parser.value(for: "--timeout") ?? "15"
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        guard let timeout = TimeInterval(timeoutValue), timeout > 0 else {
            throw CommandError.invalidOptionValue(option: "--timeout", value: timeoutValue)
        }

        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let service = NotificationService()

        switch operation {
        case "status":
            guard server == nil, topic == nil, tokenFile == nil, eventsValue == nil,
                  kindValue == nil, !apply, !confirm else {
                throw CommandError.unknownOption("notifications status accepts only --json, --timeout and --config")
            }
            let configURL = service.configurationURL(configuration: configuration, baseURL: baseURL)
            let delivery = FileManager.default.fileExists(atPath: configURL.path)
                ? try service.loadConfiguration(configuration: configuration, baseURL: baseURL)
                : nil
            let records = try service.list(configuration: configuration, baseURL: baseURL)
            let report = NotificationStatusReport(configuration: delivery, records: records)
            if json {
                print(String(data: try Serialization.encoder().encode(report), encoding: .utf8)!)
            } else {
                print(delivery == nil ? "Notifications: disabled" : "Notifications: configured")
                if let delivery {
                    print("Server/topic: \(delivery.server) / \(delivery.topic)")
                    print("Automatic events: \(delivery.automaticKinds.map(\.rawValue).joined(separator: ", "))")
                    print("Token file: \(delivery.tokenFile) (contents hidden)")
                }
                print("Outbox: \(records.count) total, \(records.filter { $0.status == .failed }.count) failed")
            }
        case "configure":
            guard let server else { throw CommandError.missingOptionValue("--server") }
            guard let topic else { throw CommandError.missingOptionValue("--topic") }
            guard let tokenFile else { throw CommandError.missingOptionValue("--token-file") }
            guard kindValue == nil else {
                throw CommandError.unknownOption("notifications configure does not accept --kind")
            }
            let kinds = try notificationKinds(from: eventsValue)
            let plan = try service.configurationPlan(
                server: server,
                topic: topic,
                tokenFile: URL.expandedFileURL(path: tokenFile, relativeTo: baseURL),
                automaticKinds: kinds,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    printNotificationConfigurationPlan(plan)
                }
                return
            }
            let saved = try service.applyConfiguration(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(saved), encoding: .utf8)!)
            } else {
                print(plan.hasChanges ? "Notification configuration saved." : "Notification configuration is unchanged.")
                print("Token remains in \(saved.tokenFile); its value was not copied into state.")
            }
        case "list":
            guard server == nil, topic == nil, tokenFile == nil, eventsValue == nil,
                  kindValue == nil, !apply, !confirm else {
                throw CommandError.unknownOption("notifications list accepts only --json, --timeout and --config")
            }
            let records = try service.list(configuration: configuration, baseURL: baseURL)
            if json {
                print(String(data: try Serialization.encoder().encode(records), encoding: .utf8)!)
            } else if records.isEmpty {
                print("Notification outbox is empty.")
            } else {
                records.forEach(printNotificationRecord)
            }
        case "test":
            guard server == nil, topic == nil, tokenFile == nil, eventsValue == nil else {
                throw CommandError.unknownOption("notifications test does not accept configuration options")
            }
            let kind = try notificationKind(from: kindValue ?? NotificationEventKind.completed.rawValue)
            guard apply else {
                print("Dry run: send a test notification for '\(kind.rawValue)'. Re-run with --apply --confirm.")
                return
            }
            guard confirm else { throw NotificationError.confirmationRequired }
            let content = notificationTestContent(kind)
            let pending = try service.emit(
                kind: kind,
                title: content.title,
                message: content.message,
                source: "notifications.test",
                configuration: configuration,
                baseURL: baseURL,
                automatic: false
            )
            let record = try service.attemptDelivery(
                id: pending.id,
                configuration: configuration,
                baseURL: baseURL,
                timeout: timeout
            )
            if json {
                print(String(data: try Serialization.encoder().encode(record), encoding: .utf8)!)
            } else {
                printNotificationRecord(record)
            }
            if record.status == .failed {
                throw NotificationError.deliveryFailed(record.lastError ?? "unknown error")
            }
        case "retry":
            guard let id = retryID else {
                throw CommandError.missingOptionValue("EVENT_ID")
            }
            guard server == nil, topic == nil, tokenFile == nil, eventsValue == nil, kindValue == nil else {
                throw CommandError.unknownOption("notifications retry does not accept configuration options")
            }
            guard apply, confirm else { throw NotificationError.confirmationRequired }
            let record = try service.attemptDelivery(
                id: id,
                configuration: configuration,
                baseURL: baseURL,
                timeout: timeout
            )
            if json {
                print(String(data: try Serialization.encoder().encode(record), encoding: .utf8)!)
            } else {
                printNotificationRecord(record)
            }
            if record.status == .failed {
                throw NotificationError.deliveryFailed(record.lastError ?? "unknown error")
            }
        default:
            throw CommandError.unknownCommand("notifications \(operation)")
        }
    }

    private static func pairing(_ arguments: [String]) throws {
        guard let operation = arguments.first else { throw CommandError.unknownCommand("pairing") }
        var optionArguments = Array(arguments.dropFirst())
        let revokeID: String?
        if operation == "revoke", let first = optionArguments.first, !first.hasPrefix("--") {
            revokeID = first
            optionArguments.removeFirst()
        } else {
            revokeID = nil
        }
        var parser = OptionParser(optionArguments)
        let configPath = try parser.value(for: "--config") ?? ConfigurationStore.defaultPath
        let label = try parser.value(for: "--label")
        let ttlOption = try parser.value(for: "--ttl")
        let portOption = try parser.value(for: "--port")
        let ttlValue = ttlOption ?? "2592000"
        let portValue = portOption ?? "8420"
        let tailscaleOption = try parser.value(for: "--tailscale")
        let apply = parser.flag("--apply")
        let confirm = parser.flag("--confirm")
        let json = parser.flag("--json")
        try parser.assertEmpty()
        if confirm, !apply { throw CommandError.unknownOption("--confirm requires --apply") }
        guard let ttl = TimeInterval(ttlValue) else {
            throw CommandError.invalidOptionValue(option: "--ttl", value: ttlValue)
        }
        guard let port = Int(portValue), (1...65_535).contains(port) else {
            throw CommandError.invalidOptionValue(option: "--port", value: portValue)
        }
        let baseURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let configuration = try ConfigurationStore().load(
            from: URL.expandedFileURL(path: configPath)
        )
        let service = PairingService()

        switch operation {
        case "status":
            guard label == nil, ttlOption == nil, portOption == nil, !apply, !confirm else {
                throw CommandError.unknownOption("pairing status accepts only --tailscale, --json and --config")
            }
            let tailscale = TailscaleService()
            let executable = try tailscale.resolvedExecutable(preferred: tailscaleOption)
            let status = try tailscale.status(executable: executable)
            if json {
                print(String(data: try Serialization.encoder().encode(status), encoding: .utf8)!)
            } else {
                print("Tailscale: \(status.online ? "online" : "offline") (\(status.backendState))")
                print("DNS: \(status.dnsName ?? "unavailable")")
                print("Addresses: \(status.addresses.joined(separator: ", "))")
                print("Online peers: \(status.peerCount)")
            }
        case "serve":
            guard label == nil, ttlOption == nil, revokeID == nil else {
                throw CommandError.unknownOption("pairing serve does not accept token options")
            }
            let tailscale = TailscaleService()
            let executable = try tailscale.resolvedExecutable(preferred: tailscaleOption)
            let plan = try tailscale.servePlan(executable: executable, port: port)
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    print("Action: \(plan.action.rawValue)")
                    print("Tailnet URL: \(plan.tailnetURL)")
                    print("Loopback target: \(plan.loopbackTarget)")
                    if plan.requiresConfirmation {
                        print("Dry run only. Start the loopback dashboard, then re-run with --apply --confirm.")
                    }
                }
                return
            }
            let result = try tailscale.applyServe(plan, confirmed: confirm)
            if json {
                print(String(data: try Serialization.encoder().encode(result), encoding: .utf8)!)
            } else {
                print("Tailscale Serve \(result.action.rawValue): \(result.tailnetURL) -> \(result.loopbackTarget)")
            }
        case "create":
            guard let label else { throw CommandError.missingOptionValue("--label") }
            guard tailscaleOption == nil, portOption == nil else {
                throw CommandError.unknownOption("pairing create does not accept --tailscale or --port")
            }
            let plan = try service.createPlan(
                label: label,
                timeToLive: ttl,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else {
                    print("Create dashboard capability for '\(plan.label)' lasting \(Int(plan.timeToLive)) seconds.")
                    print("Only a SHA-256 hash will be stored. Re-run with --apply --confirm.")
                }
                return
            }
            let credential = try service.applyCreate(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(credential), encoding: .utf8)!)
            } else {
                print("Capability token (shown once): \(credential.token)")
                print("Pair a Tailscale dashboard by appending this fragment: #capability=\(credential.token)")
                print("Expires: \(ISO8601DateFormatter().string(from: credential.summary.expiresAt))")
            }
        case "list":
            guard label == nil, tailscaleOption == nil, ttlOption == nil, portOption == nil,
                  !apply, !confirm else {
                throw CommandError.unknownOption("pairing list accepts only --json and --config")
            }
            let tokens = try service.list(configuration: configuration, baseURL: baseURL)
            if json {
                print(String(data: try Serialization.encoder().encode(tokens), encoding: .utf8)!)
            } else if tokens.isEmpty {
                print("No dashboard capability tokens.")
            } else {
                for token in tokens {
                    let state = token.revokedAt != nil ? "revoked" : (token.expiresAt > Date() ? "active" : "expired")
                    print("\(token.id)  \(state)  \(token.label)  expires=\(ISO8601DateFormatter().string(from: token.expiresAt))")
                }
            }
        case "revoke":
            guard let id = revokeID else { throw CommandError.missingOptionValue("TOKEN_ID") }
            guard label == nil, tailscaleOption == nil, ttlOption == nil, portOption == nil else {
                throw CommandError.unknownOption("pairing revoke accepts only TOKEN_ID, --apply, --confirm, --json and --config")
            }
            let plan = try service.revokePlan(
                id: id,
                configuration: configuration,
                baseURL: baseURL
            )
            guard apply else {
                if json {
                    print(String(data: try Serialization.encoder().encode(plan), encoding: .utf8)!)
                } else if plan.hasChanges {
                    print("Revoke capability \(plan.id). Dry run only; re-run with --apply --confirm.")
                } else {
                    print("Capability \(plan.id) is already revoked.")
                }
                return
            }
            let token = try service.applyRevoke(
                plan,
                configuration: configuration,
                baseURL: baseURL,
                confirmed: confirm
            )
            if json {
                print(String(data: try Serialization.encoder().encode(token), encoding: .utf8)!)
            } else {
                print("Capability revoked: \(token.id)")
            }
        default:
            throw CommandError.unknownCommand("pairing \(operation)")
        }
    }

    private static func notificationKinds(from value: String?) throws -> [NotificationEventKind] {
        guard let value else { return NotificationEventKind.allCases }
        let rawKinds = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard !rawKinds.isEmpty else {
            throw CommandError.invalidOptionValue(option: "--events", value: value)
        }
        return try rawKinds.map { try notificationKind(from: $0, option: "--events") }
    }

    private static func notificationKind(
        from value: String,
        option: String = "--kind"
    ) throws -> NotificationEventKind {
        guard let kind = NotificationEventKind(rawValue: value) else {
            throw CommandError.invalidOptionValue(option: option, value: value)
        }
        return kind
    }

    private static func notificationTestContent(
        _ kind: NotificationEventKind
    ) -> (title: String, message: String) {
        switch kind {
        case .completed:
            ("sync-codex completed", "A sync-codex operation completed successfully.")
        case .approvalRequired:
            ("sync-codex needs approval", "A reviewed plan is waiting for --apply --confirm.")
        case .error:
            ("sync-codex error", "A sync-codex operation reported an error.")
        }
    }

    private static func printNotificationConfigurationPlan(_ plan: NotificationConfigurationPlan) {
        print("Server/topic: \(plan.configuration.server) / \(plan.configuration.topic)")
        print("Automatic events: \(plan.configuration.automaticKinds.map(\.rawValue).joined(separator: ", "))")
        print("Token file: \(plan.configuration.tokenFile) (contents hidden)")
        if plan.hasChanges {
            plan.changes.forEach { print("Change: \($0)") }
            print("Dry run only. Re-run with --apply --confirm.")
        } else {
            print("Notification configuration is unchanged.")
        }
    }

    private static func printNotificationRecord(_ record: NotificationRecord) {
        print("\(record.id)  \(record.status.rawValue)  \(record.event.kind.rawValue)  attempts=\(record.attempts)")
        print("  \(record.event.title)")
        if let error = record.lastError { print("  error: \(error)") }
    }

    private static func printDaemonStatus(_ status: DaemonStatus, json: Bool) {
        if json {
            print(String(data: try! Serialization.encoder().encode(status), encoding: .utf8)!)
            return
        }
        print("Daemon cycle \(status.cycle): \(status.lastError == nil ? "completed" : "failed")")
        print("PID/version: \(status.processID) / \(status.version)")
        print("Indexed threads: \(status.indexedThreads)")
        print("Refreshed devices: \(status.refreshedDevices.joined(separator: ", "))")
        for issue in status.issues { print("Issue (\(issue.device)): \(issue.message)") }
        if let error = status.lastError { print("Error: \(error)") }
        if let next = status.nextCycleAt { print("Next cycle: \(ISO8601DateFormatter().string(from: next))") }
    }

    private static func printAgentProfileMutationPlan(_ plan: AgentProfileMutationPlan) {
        print("Action: \(plan.action.rawValue)")
        print("Profile: \(plan.profile)")
        if let device = plan.device { print("Device: \(device)") }
        if plan.changes.isEmpty {
            print("No changes.")
        } else {
            for change in plan.changes { print("Change: \(change)") }
            print("Dry run only. Re-run with --apply --confirm.")
        }
    }

    private static func printAgentProfileActivationPlan(_ plan: AgentProfileActivationPlan) {
        print("Profile/device: \(plan.profile) -> \(plan.device)")
        print("Rendered hash: \(plan.renderedHash)")
        print("Target: \(plan.targetExists ? String(plan.expectedTargetHash.prefix(12)) : "missing")")
        if plan.hasChanges {
            print("Dry run only. Activation writes AGENTS.md; re-run with --apply --confirm.")
        } else {
            print("AGENTS.md already matches the rendered profile.")
        }
    }

    private static func printLaunchAgentPlan(_ plan: LaunchAgentPlan) {
        print("Action: \(plan.action.rawValue)")
        print("Label: \(plan.label)")
        print("Plist: \(plan.plistPath)")
        if !plan.executablePath.isEmpty { print("Executable: \(plan.executablePath)") }
        if !plan.configurationPath.isEmpty { print("Config: \(plan.configurationPath)") }
        if plan.interval > 0 { print("Interval/timeout: \(plan.interval)s / \(plan.timeout)s") }
        if let backup = plan.backupPath { print("Backup: \(backup)") }
        if plan.requiresConfirmation { print("Dry run only. Re-run with --apply --confirm.") }
    }

    private static func printThreads(
        _ records: [ThreadRecord],
        projectPathMappings: [ProjectPathMapping] = []
    ) {
        if records.isEmpty {
            print("No threads found.")
            return
        }
        let formatter = ISO8601DateFormatter()
        for record in records {
            print("\(record.id)  \(record.device)  \(formatter.string(from: record.updatedAt))")
            print("  \(record.title)\(record.isArchived ? " [archived]" : "")")
            let resolvedCwd = (try? ProjectPathMappingStore.resolve(
                path: record.cwd,
                device: record.device,
                mappings: projectPathMappings
            )) ?? record.cwd
            print("  \(resolvedCwd)\(record.gitBranch.map { " [\($0)]" } ?? "")")
            if resolvedCwd != record.cwd {
                print("  moved from \(record.cwd)")
            }
        }
    }

    private static func printProjectStatus(_ report: ProjectStatusReport) {
        let repositories = report.devices.flatMap(\.repositories)
        if repositories.isEmpty {
            print("No Git repositories found.")
        } else {
            print("DEVICE\tPROJECT\tBRANCH\tUPSTREAM\tWORKTREE\tPATH")
            for repository in repositories {
                let branch = repository.branch
                    ?? repository.head.map { "detached@\($0.prefix(12))" }
                    ?? "unborn"
                let upstream: String
                if let ahead = repository.ahead, let behind = repository.behind {
                    upstream = ahead == 0 && behind == 0
                        ? "up-to-date"
                        : "ahead \(ahead), behind \(behind)"
                } else {
                    upstream = "no-upstream"
                }
                let tree = repository.workingTree
                let worktree = tree.isClean
                    ? "clean\(tree.stashes > 0 ? ", stash \(tree.stashes)" : "")"
                    : [
                        tree.staged > 0 ? "staged \(tree.staged)" : nil,
                        tree.modified > 0 ? "modified \(tree.modified)" : nil,
                        tree.untracked > 0 ? "untracked \(tree.untracked)" : nil,
                        tree.conflicted > 0 ? "conflicted \(tree.conflicted)" : nil,
                        tree.stashes > 0 ? "stash \(tree.stashes)" : nil,
                    ].compactMap { $0 }.joined(separator: ", ")
                print("\(repository.device)\t\(repository.identity)\t\(branch)\t\(upstream)\t\(worktree)\t\(repository.path)")
            }
        }
        for device in report.devices {
            for issue in device.issues {
                let path = issue.path.map { " [\($0)]" } ?? ""
                print("Issue (\(device.device))\(path): \(issue.message)")
            }
        }
        for comparison in report.comparisons {
            print(
                "Comparison (\(comparison.kind.rawValue), \(comparison.devices.joined(separator: ", "))) "
                    + "\(comparison.project): \(comparison.message)"
            )
        }
    }

    private static func printProjectSyncPlan(_ plan: ProjectSyncPlan, dryRun: Bool) {
        print("Action: \(plan.action.rawValue)")
        print("Project: \(plan.project)")
        print("Source: \(plan.sourceDevice)\(plan.sourcePath.map { " (\($0))" } ?? "")")
        print("Target: \(plan.targetDevice)\(plan.destinationPath.map { " (\($0))" } ?? "")")
        if let branch = plan.branch, let head = plan.expectedHead {
            print("Revision: \(branch) @ \(head)")
        }
        if let preflight = plan.preflight {
            print("Preflight:")
            print("  clone root: \(preflight.cloneRootExists && preflight.cloneRootWritable ? "ready" : "not ready")")
            print("  destination: \(preflight.destinationAvailable ? "available" : "exists")")
            print("  credentials: \(preflight.credentialsAvailable ? "ready" : "unavailable")")
            print("  branch on remote: \(preflight.branchAvailable ? "yes" : "no")")
            print("  source commit on remote: \(preflight.expectedCommitAvailable ? "yes" : "no")")
        }
        if let preflight = plan.fastForwardPreflight {
            print("Fast-forward preflight:")
            print("  repository: \(preflight.repositoryPath)")
            print("  credentials: \(preflight.credentialsAvailable ? "ready" : "unavailable")")
            print("  remote branch: \(preflight.branchAvailable ? "ready" : "missing")")
            print("  identity/branch/HEAD unchanged: \(preflight.identityMatches && preflight.branchMatches && preflight.currentHeadMatches ? "yes" : "no")")
            print("  working tree/stash: \(preflight.workingTreeClean && preflight.stashEmpty ? "clean" : "blocked")")
            print("  ancestry: \(preflight.ancestryVerified ? "fast-forward verified" : "will verify after fetch")")
        }
        for warning in plan.warnings { print("Warning: \(warning)") }
        for blocker in plan.blockers { print("Blocked: \(blocker)") }
        if dryRun, plan.action == .clone || plan.action == .fastForward {
            print("Dry run only. Review this plan, then re-run with --apply --confirm.")
        }
    }

    private static func printResumeReadiness(_ report: ResumeReadinessReport) {
        print("Resume readiness: \(report.state.rawValue)")
        print("Thread: \(report.threadID)")
        print("Owner: \(report.owningDevice)")
        print("Target: \(report.targetDevice)")
        print("Working directory: \(report.resolvedWorkingDirectory)")
        if let identity = report.projectIdentity { print("Project: \(identity)") }
        if let repository = report.repository {
            print("Repository: \(repository.path)")
            print("Revision: \(repository.branch ?? "detached") @ \(repository.head ?? "no HEAD")")
        }
        if let commit = report.requiredCommit {
            let state = report.commitAvailability?.available == true ? "available" : "unavailable"
            print("Required commit: \(commit) (\(state))")
        }
        for warning in report.warnings { print("Warning: \(warning)") }
        for issue in report.issues { print("Blocked: \(issue)") }
        if !report.ready {
            let alternative = report.owningHostAlternative
            print("Owning host alternative: \(alternative.device) via '\(alternative.command)'")
        }
    }

    private static func printProjectHandoffPlan(_ plan: ProjectHandoffPlan) {
        print("Action: \(plan.action.rawValue)")
        print("Handoff: \(plan.handoffID)")
        print("Thread: \(plan.sourceThreadID) (\(plan.sourceDevice) -> \(plan.targetDevice))")
        print("Project: \(plan.projectIdentity)")
        print("Source: \(plan.sourceRepositoryPath)")
        print("Target: \(plan.targetRepositoryPath)")
        print("Bundle: \(plan.unpushedCommitCount) commit(s), \(plan.sourceBranch) \(plan.sourceUpstreamHead) -> \(plan.sourceHead)")
        print("Target branch: \(plan.handoffBranch)")
        print("Thread fork cwd: \(plan.targetWorkingDirectory)")
        for warning in plan.warnings { print("Warning: \(warning)") }
        for blocker in plan.blockers { print("Blocked: \(blocker)") }
        if plan.readyToApply {
            print("Dry run only. Review this plan, then re-run with --apply --confirm.")
        }
    }

    private static func printConfigurationUpgradePlan(_ plan: ConfigurationUpgradePlan) {
        print("Configuration: \(plan.configurationPath)")
        print("Schema: \(plan.fromSchemaVersion) -> \(plan.toSchemaVersion)")
        if plan.upgradeRequired {
            for change in plan.changes { print("Change: \(change)") }
            if let backup = plan.backupPath { print("Backup: \(backup)") }
            print("Dry run only. Re-run with 'config upgrade --apply --confirm'.")
        } else {
            print("Configuration is current; no upgrade required.")
        }
    }

    private static func printDeviceRenamePlan(_ plan: DeviceRenamePlan) {
        print("Device: \(plan.oldName) -> \(plan.newName)")
        print("Threads: \(plan.affectedThreads)")
        print("Project mappings: \(plan.affectedProjectMappings)")
        print("Handoff records: \(plan.affectedHandoffRecords)")
        print("AGENTS profile assignments: \(plan.affectedProfileAssignments)")
        print("AGENTS state moves: \(plan.agentStateMoves.count)")
        print("Scan cache move: \(plan.scanCacheMove == nil ? "none" : "yes")")
        print("Search cache move: \(plan.searchCacheMove == nil ? "none" : "yes")")
        print("Backup: \(plan.backupDirectory)")
        for blocker in plan.blockers { print("Blocked: \(blocker)") }
        if plan.readyToApply {
            print("Dry run only. Re-run with --apply --confirm.")
        }
    }

    private static func printProjectHandoffRecord(_ record: ProjectHandoffRecord) {
        print("\(record.handoffID)  \(record.status.rawValue)  \(record.sourceDevice) -> \(record.targetDevice)")
        print("  source thread: \(record.sourceThreadID)")
        if let destination = record.destinationThreadID { print("  destination thread: \(destination)") }
        print("  project: \(record.projectIdentity)")
        print("  branch: \(record.handoffBranch) @ \(record.sourceHead)")
        print("  bundle: \(record.bundleBytes) bytes, sha256 \(record.bundleSHA256)")
        if let error = record.error { print("  error: \(error)") }
    }

    private static func printHelp() {
        print(
            """
            sync-codex \(SyncCodexVersion.current)

            Usage:
              sync-codex init [--config PATH] [--force]
              sync-codex config status [--json] [--config PATH]
              sync-codex config upgrade [--apply --confirm] [--json] [--config PATH]
              sync-codex scan [--codex-home PATH] [--device NAME] [--cache PATH] [--stats] [--json]
              sync-codex index refresh [--timeout SECONDS] [--json] [--config PATH]
              sync-codex threads [--config PATH] [--query TEXT] [--device NAME] [--active | --archived] [--json]
              sync-codex threads search --query TEXT [--device NAME] [--project ID] [--timeout SECONDS] [--json] [--config PATH]
              sync-codex threads groups [--device NAME] [--json] [--config PATH]
              sync-codex projects status [--device NAME] [--json] [--config PATH]
              sync-codex projects sync --project ID --from DEVICE --to DEVICE [--destination PATH] [--apply --confirm] [--json] [--config PATH]
              sync-codex projects relocate --from OLD_PATH --to NEW_PATH [--device NAME] [--config PATH]
              sync-codex projects list [--device NAME] [--json] [--config PATH]
              sync-codex projects remove --from OLD_PATH [--device NAME] [--config PATH]
              sync-codex devices rename --from OLD_NAME --to NEW_NAME [--apply --confirm] [--json] [--config PATH]
              sync-codex agents status [--config PATH]
              sync-codex agents diff --from DEVICE --to DEVICE [--config PATH]
              sync-codex agents sync --from DEVICE --to DEVICE [--force] [--config PATH]
              sync-codex agents backups list --device DEVICE [--json] [--config PATH]
              sync-codex agents backups restore --device DEVICE --backup NAME [--apply --confirm] [--json] [--config PATH]
              sync-codex agents backups prune --device DEVICE --keep COUNT [--apply --confirm] [--json] [--config PATH]
              sync-codex agents profiles list [--json] [--config PATH]
              sync-codex agents profiles set --name NAME --file PATH [--apply --confirm] [--json] [--config PATH]
              sync-codex agents profiles assign --device DEVICE --profile NAME [--overlay-file PATH] [--apply --confirm] [--json] [--config PATH]
              sync-codex agents profiles render --device DEVICE [--config PATH]
              sync-codex agents profiles activate --device DEVICE [--apply --confirm] [--json] [--config PATH]
              sync-codex resume THREAD_ID [--prompt TEXT] [--dry-run] [--check] [--on DEVICE] [--project-from DEVICE] [--destination PATH] [--apply --confirm] [--json] [--config PATH]
              sync-codex handoff THREAD_ID --to DEVICE [--apply --confirm] [--json] [--config PATH]
              sync-codex handoff list [--json] [--config PATH]
              sync-codex handoff show HANDOFF_ID [--json] [--config PATH]
              sync-codex daemon once [--timeout SECONDS] [--json] [--config PATH]
              sync-codex daemon run [--interval SECONDS] [--timeout SECONDS] [--config PATH]
              sync-codex daemon status [--json] [--config PATH]
              sync-codex daemon install [--executable PATH] [--interval SECONDS] [--timeout SECONDS] [--apply --confirm] [--load] [--json] [--config PATH]
              sync-codex daemon uninstall [--apply --confirm] [--json] [--config PATH]
              sync-codex dashboard snapshot [--json] [--timeout SECONDS] [--config PATH]
              sync-codex dashboard serve [--port PORT] [--timeout SECONDS] [--config PATH]
              sync-codex notifications status [--json] [--config PATH]
              sync-codex notifications configure --server HTTPS_URL --topic TOPIC --token-file PATH [--events completed,approvalRequired,error] [--apply --confirm] [--json] [--config PATH]
              sync-codex notifications list [--json] [--config PATH]
              sync-codex notifications test [--kind completed|approvalRequired|error] [--apply --confirm] [--timeout SECONDS] [--json] [--config PATH]
              sync-codex notifications retry EVENT_ID --apply --confirm [--timeout SECONDS] [--json] [--config PATH]
              sync-codex pairing status [--tailscale PATH] [--json] [--config PATH]
              sync-codex pairing serve [--port PORT] [--tailscale PATH] [--apply --confirm] [--json] [--config PATH]
              sync-codex pairing create --label LABEL [--ttl SECONDS] [--apply --confirm] [--json] [--config PATH]
              sync-codex pairing list [--json] [--config PATH]
              sync-codex pairing revoke TOKEN_ID [--apply --confirm] [--json] [--config PATH]
              sync-codex doctor [--json] [--config PATH]
              sync-codex version
            """
        )
    }
}

private struct NotificationStatusReport: Codable {
    var configuration: NotificationConfiguration?
    var records: [NotificationRecord]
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

    mutating func values(for option: String) throws -> [String] {
        var result: [String] = []
        while let value = try value(for: option) {
            result.append(value)
        }
        return result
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
