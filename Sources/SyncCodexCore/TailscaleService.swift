import Foundation

public struct TailscaleStatus: Codable, Equatable, Sendable {
    public var backendState: String
    public var online: Bool
    public var dnsName: String?
    public var addresses: [String]
    public var peerCount: Int
    public var version: String?

    public var dashboardURL: String? {
        dnsName.map { "https://\($0.trimmingCharacters(in: CharacterSet(charactersIn: ".")))" }
    }
}

public struct TailscaleServePlan: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case configure
        case noChanges
    }

    public var action: Action
    public var executablePath: String
    public var port: Int
    public var loopbackTarget: String
    public var tailnetURL: String
    public var expectedServeStatusHash: String
    public var requiresConfirmation: Bool
}

public struct TailscaleServeResult: Codable, Equatable, Sendable {
    public var action: TailscaleServePlan.Action
    public var tailnetURL: String
    public var loopbackTarget: String
}

public enum TailscaleError: Error, CustomStringConvertible {
    case confirmationRequired
    case invalidPort(Int)
    case invalidStatus(String)
    case notOnline(String)
    case stalePlan
    case unavailable(String)

    public var description: String {
        switch self {
        case .confirmationRequired:
            return "Tailscale Serve changes tailnet routing; pass --apply --confirm after reviewing the plan"
        case .invalidPort(let port):
            return "invalid dashboard port for Tailscale Serve: \(port)"
        case .invalidStatus(let message):
            return "could not decode Tailscale status: \(message)"
        case .notOnline(let state):
            return "Tailscale is not online (backend state: \(state))"
        case .stalePlan:
            return "Tailscale Serve state changed after planning; generate a new plan"
        case .unavailable(let path):
            return "Tailscale CLI is unavailable or not executable: \(path)"
        }
    }
}

public struct TailscaleService {
    private let processRunner: ProcessRunner
    private let fileManager: FileManager

    public init(
        processRunner: ProcessRunner = ProcessRunner(),
        fileManager: FileManager = .default
    ) {
        self.processRunner = processRunner
        self.fileManager = fileManager
    }

    public func resolvedExecutable(preferred: String? = nil) throws -> String {
        let candidates = preferred.map { [$0] } ?? [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
        ]
        guard let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            throw TailscaleError.unavailable(preferred ?? candidates.joined(separator: ", "))
        }
        return path
    }

    public func status(executable: String) throws -> TailscaleStatus {
        guard fileManager.isExecutableFile(atPath: executable) else {
            throw TailscaleError.unavailable(executable)
        }
        let result = try processRunner.run(
            executable: executable,
            arguments: ["status", "--json"],
            timeout: 10
        )
        do {
            let value = try JSONDecoder().decode(TailscaleStatusEnvelope.self, from: result.stdout)
            return TailscaleStatus(
                backendState: value.backendState,
                online: value.selfNode?.online ?? false,
                dnsName: value.selfNode?.dnsName,
                addresses: value.selfNode?.tailscaleIPs ?? [],
                peerCount: value.peer?.values.filter { $0.online == true }.count ?? 0,
                version: value.version
            )
        } catch {
            throw TailscaleError.invalidStatus(String(describing: error))
        }
    }

    public func servePlan(executable: String, port: Int) throws -> TailscaleServePlan {
        guard (1...65_535).contains(port) else { throw TailscaleError.invalidPort(port) }
        let tailscale = try status(executable: executable)
        guard tailscale.backendState == "Running", tailscale.online else {
            throw TailscaleError.notOnline(tailscale.backendState)
        }
        guard let tailnetURL = tailscale.dashboardURL else {
            throw TailscaleError.invalidStatus("Self.DNSName is missing")
        }
        let serve = try serveStatus(executable: executable)
        let target = "http://127.0.0.1:\(port)"
        let configured = String(decoding: serve.data, as: UTF8.self).contains(target)
        return TailscaleServePlan(
            action: configured ? .noChanges : .configure,
            executablePath: executable,
            port: port,
            loopbackTarget: target,
            tailnetURL: tailnetURL,
            expectedServeStatusHash: serve.hash,
            requiresConfirmation: !configured
        )
    }

    public func applyServe(
        _ plan: TailscaleServePlan,
        confirmed: Bool
    ) throws -> TailscaleServeResult {
        guard try serveStatus(executable: plan.executablePath).hash
                == plan.expectedServeStatusHash else { throw TailscaleError.stalePlan }
        if plan.action == .configure {
            guard confirmed else { throw TailscaleError.confirmationRequired }
            _ = try processRunner.run(
                executable: plan.executablePath,
                arguments: ["serve", "--bg", String(plan.port)],
                timeout: 30
            )
            let applied = try serveStatus(executable: plan.executablePath)
            guard String(decoding: applied.data, as: UTF8.self).contains(plan.loopbackTarget) else {
                throw TailscaleError.invalidStatus("Serve did not report the planned loopback target")
            }
        }
        return TailscaleServeResult(
            action: plan.action,
            tailnetURL: plan.tailnetURL,
            loopbackTarget: plan.loopbackTarget
        )
    }

    private func serveStatus(executable: String) throws -> (data: Data, hash: String) {
        let result = try processRunner.run(
            executable: executable,
            arguments: ["serve", "status", "--json"],
            check: false,
            timeout: 10
        )
        let fingerprint = Data(String(result.exitCode).utf8) + result.stdout + result.stderr
        return (result.stdout, ContentHash.sha256(String(decoding: fingerprint, as: UTF8.self)))
    }
}

private struct TailscaleStatusEnvelope: Decodable {
    var version: String?
    var backendState: String
    var selfNode: TailscaleNode?
    var peer: [String: TailscaleNode]?

    enum CodingKeys: String, CodingKey {
        case version = "Version"
        case backendState = "BackendState"
        case selfNode = "Self"
        case peer = "Peer"
    }
}

private struct TailscaleNode: Decodable {
    var online: Bool?
    var dnsName: String?
    var tailscaleIPs: [String]?

    enum CodingKeys: String, CodingKey {
        case online = "Online"
        case dnsName = "DNSName"
        case tailscaleIPs = "TailscaleIPs"
    }
}
