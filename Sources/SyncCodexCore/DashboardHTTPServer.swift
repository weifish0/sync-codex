import Darwin
import Foundation

public enum DashboardServerError: Error, CustomStringConvertible {
    case invalidPort(Int)
    case missingResource(String)
    case socket(String)

    public var description: String {
        switch self {
        case .invalidPort(let port):
            return "dashboard port must be between 1 and 65535: \(port)"
        case .missingResource(let name):
            return "dashboard resource is missing: \(name)"
        case .socket(let message):
            return "dashboard server socket error: \(message)"
        }
    }
}

public struct DashboardHTTPRequest: Equatable, Sendable {
    public var method: String
    public var target: String
    public var headers: [String: String]

    public init(method: String, target: String, headers: [String: String] = [:]) {
        self.method = method
        self.target = target
        self.headers = headers.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
    }
}

public struct DashboardHTTPResponse: Equatable, Sendable {
    public var status: Int
    public var contentType: String
    public var body: Data
    public var headers: [String: String]

    public init(
        status: Int,
        contentType: String,
        body: Data,
        headers: [String: String] = [:]
    ) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.headers = headers
    }
}

public struct DashboardAssets: Sendable {
    public var html: Data
    public var css: Data
    public var javaScript: Data

    public init(html: Data, css: Data, javaScript: Data) {
        self.html = html
        self.css = css
        self.javaScript = javaScript
    }

    public static func bundled() throws -> DashboardAssets {
        DashboardAssets(
            html: try load(name: "index", extension: "html"),
            css: try load(name: "styles", extension: "css"),
            javaScript: try load(name: "app", extension: "js")
        )
    }

    private static func load(name: String, extension fileExtension: String) throws -> Data {
        guard let url = Bundle.module.url(
            forResource: name,
            withExtension: fileExtension,
            subdirectory: "Dashboard"
        ) ?? Bundle.module.url(forResource: name, withExtension: fileExtension) else {
            throw DashboardServerError.missingResource("\(name).\(fileExtension)")
        }
        return try Data(contentsOf: url)
    }
}

public struct DashboardHTTPApplication {
    private let configuration: SyncCodexConfiguration
    private let baseURL: URL
    private let timeout: TimeInterval
    private let assets: DashboardAssets
    private let dashboardService: DashboardService
    private let pairingService: PairingService

    public init(
        configuration: SyncCodexConfiguration,
        baseURL: URL,
        timeout: TimeInterval = 15,
        assets: DashboardAssets? = nil,
        dashboardService: DashboardService = DashboardService(),
        pairingService: PairingService = PairingService()
    ) throws {
        self.configuration = configuration
        self.baseURL = baseURL
        self.timeout = timeout
        self.assets = try assets ?? DashboardAssets.bundled()
        self.dashboardService = dashboardService
        self.pairingService = pairingService
    }

    public func respond(to request: DashboardHTTPRequest) -> DashboardHTTPResponse {
        guard request.method == "GET" else {
            return textResponse(status: 405, text: "Method Not Allowed\n", headers: ["Allow": "GET"])
        }
        guard let components = URLComponents(string: request.target) else {
            return textResponse(status: 400, text: "Bad Request\n")
        }
        do {
            switch components.path {
            case "/", "/index.html":
                return response(contentType: "text/html; charset=utf-8", body: assets.html)
            case "/styles.css":
                return response(contentType: "text/css; charset=utf-8", body: assets.css)
            case "/app.js":
                return response(contentType: "text/javascript; charset=utf-8", body: assets.javaScript)
            case "/healthz":
                return textResponse(status: 200, text: "ok\n")
            case "/api/snapshot":
                guard authorized(request) else { return unauthorizedResponse() }
                let snapshot = try dashboardService.snapshot(
                    configuration: configuration,
                    baseURL: baseURL
                )
                return jsonResponse(snapshot)
            case "/api/search":
                guard authorized(request) else { return unauthorizedResponse() }
                let query = components.queryItems?
                    .first(where: { $0.name == "q" })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !query.isEmpty else {
                    return jsonError(status: 400, message: "Search query cannot be empty.")
                }
                let report = try dashboardService.search(
                    query: query,
                    configuration: configuration,
                    baseURL: baseURL,
                    timeout: timeout
                )
                return jsonResponse(report)
            default:
                return textResponse(status: 404, text: "Not Found\n")
            }
        } catch {
            return jsonError(status: 500, message: String(describing: error))
        }
    }

    private func authorized(_ request: DashboardHTTPRequest) -> Bool {
        // Direct loopback access remains local-first. Tailscale Serve injects and protects
        // this identity header, so proxied API requests additionally need a scoped token.
        guard request.headers["tailscale-user-login"] != nil else { return true }
        guard let authorization = request.headers["authorization"],
              authorization.hasPrefix("Bearer ") else { return false }
        let token = String(authorization.dropFirst("Bearer ".count))
        return (try? pairingService.validate(
            token: token,
            configuration: configuration,
            baseURL: baseURL
        )) != nil
    }

    private func unauthorizedResponse() -> DashboardHTTPResponse {
        let body = (try? Serialization.encoder(pretty: false).encode(
            DashboardAPIError(error: "A valid dashboard capability token is required.")
        )) ?? Data("{\"error\":\"Unauthorized\"}".utf8)
        return response(
            status: 401,
            contentType: "application/json; charset=utf-8",
            body: body,
            headers: ["WWW-Authenticate": "Bearer realm=\"sync-codex-dashboard\""]
        )
    }

    private func jsonResponse<T: Encodable>(_ value: T) -> DashboardHTTPResponse {
        do {
            return response(
                contentType: "application/json; charset=utf-8",
                body: try Serialization.encoder(pretty: false).encode(value)
            )
        } catch {
            return jsonError(status: 500, message: String(describing: error))
        }
    }

    private func jsonError(status: Int, message: String) -> DashboardHTTPResponse {
        let body = (try? Serialization.encoder(pretty: false).encode(
            DashboardAPIError(error: message)
        )) ?? Data("{\"error\":\"Internal Server Error\"}".utf8)
        return response(
            status: status,
            contentType: "application/json; charset=utf-8",
            body: body
        )
    }

    private func textResponse(
        status: Int,
        text: String,
        headers: [String: String] = [:]
    ) -> DashboardHTTPResponse {
        response(
            status: status,
            contentType: "text/plain; charset=utf-8",
            body: Data(text.utf8),
            headers: headers
        )
    }

    private func response(
        status: Int = 200,
        contentType: String,
        body: Data,
        headers: [String: String] = [:]
    ) -> DashboardHTTPResponse {
        var securityHeaders = [
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'self'; connect-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "X-Frame-Options": "DENY",
        ]
        for (name, value) in headers { securityHeaders[name] = value }
        return DashboardHTTPResponse(
            status: status,
            contentType: contentType,
            body: body,
            headers: securityHeaders
        )
    }
}

private struct DashboardAPIError: Encodable {
    var error: String
}

public struct DashboardHTTPServer {
    private let application: DashboardHTTPApplication

    public init(application: DashboardHTTPApplication) {
        self.application = application
    }

    public func serve(port: Int) throws -> Never {
        guard (1...65_535).contains(port) else { throw DashboardServerError.invalidPort(port) }
        signal(SIGPIPE, SIG_IGN)
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw socketError("socket") }
        defer { Darwin.close(descriptor) }

        var reuseAddress: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuseAddress,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else { throw socketError("setsockopt") }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            throw socketError("inet_pton")
        }
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw socketError("bind") }
        guard Darwin.listen(descriptor, 16) == 0 else { throw socketError("listen") }

        print("sync-codex dashboard: http://127.0.0.1:\(port)")
        fflush(stdout)
        while true {
            let client = Darwin.accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                throw socketError("accept")
            }
            handle(client: client)
            Darwin.close(client)
        }
    }

    private func handle(client: Int32) {
        let response: DashboardHTTPResponse
        do {
            let request = try readRequest(client: client)
            response = application.respond(to: request)
        } catch {
            response = DashboardHTTPResponse(
                status: 400,
                contentType: "text/plain; charset=utf-8",
                body: Data("Bad Request\n".utf8),
                headers: ["Connection": "close", "X-Content-Type-Options": "nosniff"]
            )
        }
        write(response: response, client: client)
    }

    private func readRequest(client: Int32) throws -> DashboardHTTPRequest {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            let received = buffer.withUnsafeMutableBytes {
                Darwin.recv(client, $0.baseAddress, $0.count, 0)
            }
            guard received > 0 else { throw DashboardServerError.socket("connection closed") }
            data.append(buffer, count: received)
            if data.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        guard data.count < 65_536,
              let string = String(data: data, encoding: .utf8),
              let firstLine = string.components(separatedBy: "\r\n").first else {
            throw DashboardServerError.socket("request headers are invalid or too large")
        }
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3,
              parts[2].hasPrefix("HTTP/1.") else {
            throw DashboardServerError.socket("request line is invalid")
        }
        var headers: [String: String] = [:]
        for line in string.components(separatedBy: "\r\n").dropFirst() where !line.isEmpty {
            guard let separator = line.firstIndex(of: ":") else {
                throw DashboardServerError.socket("request header is invalid")
            }
            let name = line[..<separator].lowercased()
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, headers[name] == nil else {
                throw DashboardServerError.socket("duplicate or empty request header")
            }
            headers[name] = value
        }
        return DashboardHTTPRequest(
            method: String(parts[0]),
            target: String(parts[1]),
            headers: headers
        )
    }

    private func write(response: DashboardHTTPResponse, client: Int32) {
        let reason: String
        switch response.status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        default: reason = "Internal Server Error"
        }
        var headers = response.headers
        headers["Connection"] = "close"
        headers["Content-Length"] = String(response.body.count)
        headers["Content-Type"] = response.contentType
        var lines = ["HTTP/1.1 \(response.status) \(reason)"]
        lines += headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        sendAll(head + response.body, client: client)
    }

    private func sendAll(_ data: Data, client: Int32) {
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.send(client, baseAddress.advanced(by: offset), bytes.count - offset, 0)
                if sent <= 0 { return }
                offset += sent
            }
        }
    }

    private func socketError(_ operation: String) -> DashboardServerError {
        DashboardServerError.socket("\(operation) failed: \(String(cString: strerror(errno)))")
    }
}
