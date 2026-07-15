import Foundation

public struct DoctorReport: Codable, Equatable, Sendable {
    public struct DeviceReport: Codable, Equatable, Sendable {
        public var device: String
        public var kind: DeviceConfiguration.Kind
        public var reachable: Bool
        public var sessionsAvailable: Bool
        public var codexVersion: String?
        public var scannerVersion: String?
        public var issues: [String]

        public init(
            device: String,
            kind: DeviceConfiguration.Kind,
            reachable: Bool,
            sessionsAvailable: Bool,
            codexVersion: String?,
            scannerVersion: String?,
            issues: [String]
        ) {
            self.device = device
            self.kind = kind
            self.reachable = reachable
            self.sessionsAvailable = sessionsAvailable
            self.codexVersion = codexVersion
            self.scannerVersion = scannerVersion
            self.issues = issues
        }
    }

    public var healthy: Bool
    public var generatedAt: Date
    public var devices: [DeviceReport]

    public init(generatedAt: Date = Date(), devices: [DeviceReport]) {
        self.generatedAt = generatedAt
        self.devices = devices
        self.healthy = devices.allSatisfy { $0.issues.isEmpty }
    }
}

public struct DoctorService {
    private let processRunner: ProcessRunner

    public init(processRunner: ProcessRunner = ProcessRunner()) {
        self.processRunner = processRunner
    }

    public func diagnose(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        index: ThreadIndex?
    ) -> DoctorReport {
        DoctorReport(devices: configuration.devices.map { device in
            switch device.kind {
            case .local:
                diagnoseLocal(device, baseURL: baseURL, index: index)
            case .ssh:
                diagnoseRemote(device, index: index)
            }
        })
    }

    private func diagnoseLocal(
        _ device: DeviceConfiguration,
        baseURL: URL,
        index: ThreadIndex?
    ) -> DoctorReport.DeviceReport {
        var issues: [String] = []
        let sessions = URL.expandedFileURL(path: device.codexHome, relativeTo: baseURL)
            .appendingPathComponent("sessions", isDirectory: true)
        var isDirectory: ObjCBool = false
        let sessionsAvailable = FileManager.default.fileExists(
            atPath: sessions.path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
        if !sessionsAvailable { issues.append("sessions directory is missing") }

        let codex = device.codexExecutable ?? "codex"
        let version = localVersion(command: codex)
        if version == nil { issues.append("Codex CLI is unavailable") }
        appendVersionDriftIssue(
            device: device.name,
            installedVersion: version,
            index: index,
            issues: &issues
        )
        return DoctorReport.DeviceReport(
            device: device.name,
            kind: device.kind,
            reachable: true,
            sessionsAvailable: sessionsAvailable,
            codexVersion: version,
            scannerVersion: SyncCodexVersion.current,
            issues: issues
        )
    }

    private func diagnoseRemote(
        _ device: DeviceConfiguration,
        index: ThreadIndex?
    ) -> DoctorReport.DeviceReport {
        guard let host = device.host else {
            return DoctorReport.DeviceReport(
                device: device.name,
                kind: device.kind,
                reachable: false,
                sessionsAvailable: false,
                codexVersion: nil,
                scannerVersion: nil,
                issues: ["SSH host is missing"]
            )
        }
        var issues: [String] = []
        let connectivity = try? processRunner.run(
            executable: "/usr/bin/ssh",
            arguments: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", host, "true"],
            check: false
        )
        let reachable = connectivity?.exitCode == 0
        guard reachable else {
            return DoctorReport.DeviceReport(
                device: device.name,
                kind: device.kind,
                reachable: false,
                sessionsAvailable: false,
                codexVersion: nil,
                scannerVersion: nil,
                issues: ["SSH connection failed"]
            )
        }

        let codex = device.codexExecutable ?? "codex"
        let codexVersion = remoteVersion(host: host, command: codex)
        let scannerVersion = remoteVersion(host: host, command: device.executable)
        if codexVersion == nil { issues.append("Codex CLI is unavailable over non-interactive SSH") }
        if scannerVersion == nil { issues.append("sync-codex scanner is unavailable over non-interactive SSH") }

        let scanCommand = [
            device.executable,
            "scan",
            "--json",
            "--codex-home", device.codexHome,
            "--device", device.name,
        ]
            .map(ShellEscaping.quote)
            .joined(separator: " ")
        let sessionResult = try? processRunner.run(
            executable: "/usr/bin/ssh",
            arguments: ["-o", "BatchMode=yes", host, scanCommand],
            check: false
        )
        let sessionsAvailable = sessionResult?.exitCode == 0
        if !sessionsAvailable { issues.append("sessions directory is missing") }
        appendVersionDriftIssue(
            device: device.name,
            installedVersion: codexVersion,
            index: index,
            issues: &issues
        )

        return DoctorReport.DeviceReport(
            device: device.name,
            kind: device.kind,
            reachable: true,
            sessionsAvailable: sessionsAvailable,
            codexVersion: codexVersion,
            scannerVersion: scannerVersion,
            issues: issues
        )
    }

    private func localVersion(command: String) -> String? {
        let launch: (String, [String]) = command.contains("/")
            ? (command, ["--version"])
            : ("/usr/bin/env", [command, "--version"])
        guard
            let result = try? processRunner.run(
                executable: launch.0,
                arguments: launch.1,
                check: false
            ),
            result.exitCode == 0
        else { return nil }
        return normalizedVersion(result.stdout)
    }

    private func remoteVersion(host: String, command: String) -> String? {
        let remoteCommand = [command, "--version"].map(ShellEscaping.quote).joined(separator: " ")
        guard
            let result = try? processRunner.run(
                executable: "/usr/bin/ssh",
                arguments: ["-o", "BatchMode=yes", host, remoteCommand],
                check: false
            ),
            result.exitCode == 0
        else { return nil }
        return normalizedVersion(result.stdout)
    }

    private func normalizedVersion(_ data: Data) -> String? {
        let value = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private func appendVersionDriftIssue(
        device: String,
        installedVersion: String?,
        index: ThreadIndex?,
        issues: inout [String]
    ) {
        guard
            let installedVersion,
            let recorded = index?.threads.first(where: { $0.device == device })?.codexVersion,
            !installedVersion.contains(recorded)
        else { return }
        issues.append("installed Codex version differs from the latest indexed session (\(recorded))")
    }
}
