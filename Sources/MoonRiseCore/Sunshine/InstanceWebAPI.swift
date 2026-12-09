import Foundation
import OSLog
import Security

/// PIN 提交结果错误。
public enum InstanceWebAPIError: LocalizedError {
    case noCredentials        // 实例 Web 凭据未预置（用户已自设或实例未就绪）
    case invalidPin
    case http(Int, String)    // 状态码 + 响应体摘录
    case identityMismatch     // 端口上的服务与该槽受管证书不符（不发送凭据、不写）

    public var errorDescription: String? {
        switch self {
        case .noCredentials:
            return "实例 Web 凭据未预置（用户已自设或实例未就绪）"
        case .invalidPin:
            return "PIN 必须为 4 位数字"
        case .http(let code, let body):
            let excerpt = body.isEmpty ? "" : "：\(body.prefix(160))"
            return "实例 Web UI 请求失败（HTTP \(code)）\(excerpt)"
        case .identityMismatch:
            return "该端口上的服务与本屏受管实例证书不符（可能是其他进程占用了端口），已停止请求"
        }
    }
}

/// 扩展屏实例的 Sunshine Web UI API（D3/D4）：凭据预置、待配对列表、PIN 提交。
/// 鉴权 = HTTP Basic；凭据由 MoonRise 随机生成并存实例 credentials/webui.json（0600）。
/// 传输安全：仅连 loopback 的 https://localhost:<base+1>；以槽内受管证书（credentials/cacert.pem）
/// pin 服务端叶证书——不匹配即取消请求，凭据与写操作绝不发往身份不符的端口；不跟随重定向。
public enum InstanceWebAPI {
    /// 实例 Web UI 凭据（MoonRise 生成）。
    public struct Credentials: Codable, Equatable, Sendable {
        public var username: String
        public var password: String

        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    /// 待配对会话（GET /api/pin 返回项）。
    public struct PendingPairing: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let address: String
    }

    public enum ProbeResult: Equatable, Sendable {
        case empty          // 凭据为空（预期内的 /welcome 跳转）
        case configured     // 已设凭据（401）
        case offline        // 不可达 / 身份不符
    }

    // MARK: - 路径与端口

    public static func webPort(base: Int) -> Int { base + 1 }

    public static func webUICredentialsURL(for slotID: UUID) -> URL {
        InstanceConf.credentialsDirectory(for: slotID).appendingPathComponent("webui.json")
    }

    // MARK: - 纯函数（可测）

    /// Basic auth 请求头值。
    public static func basicAuthHeader(_ credentials: Credentials) -> String {
        let raw = "\(credentials.username):\(credentials.password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    /// 解析 GET /api/pin 响应：{"pairings": [{"id","name","address"}]}。
    public static func parsePendingPairings(_ data: Data) -> [PendingPairing] {
        struct Wrapper: Decodable { let pairings: [PendingPairing]? }
        return (try? JSONDecoder().decode(Wrapper.self, from: data))?.pairings ?? []
    }

    /// PIN 合法性：4 位数字。
    public static func isValidPin(_ pin: String) -> Bool {
        pin.count == 4 && pin.allSatisfy(\.isNumber)
    }

    /// 生成随机凭据。
    public static func generateCredentials() -> Credentials {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz")
        let user = "moonrise-" + String((0..<6).map { _ in alphabet.randomElement()! })
        return Credentials(username: user, password: UUID().uuidString)
    }

    // MARK: - 凭据存取

    public static func loadCredentials(from url: URL) -> Credentials? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public static func saveCredentials(_ credentials: Credentials, to url: URL) throws {
        try Paths.ensureParentDirectory(of: url)
        let data = try JSONEncoder().encode(credentials)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func loadCredentials(for slotID: UUID) -> Credentials? {
        loadCredentials(from: webUICredentialsURL(for: slotID))
    }

    // MARK: - 证书 pin（纯函数，可测）

    /// PEM 证书 → DER 数据（取 ---BEGIN/END--- 之间 base64；解析失败返回 nil）。
    public static func derCertificateData(fromPEM text: String) -> Data? {
        let lines = text
            .components(separatedBy: .newlines)
            .filter { !$0.contains("-----") }
        let joined = lines.joined()
        return Data(base64Encoded: joined)
    }

    /// 服务端叶证书 DER 是否与期望证书一致。
    public static func matchesExpectedCertificate(_ serverLeaf: Data, expected: Data?) -> Bool {
        guard let expected else { return false }
        return serverLeaf == expected
    }

    // MARK: - 网络

    private static let log = Logger(subsystem: "com.rexzhang.moonrise", category: "pairing")

    /// 逐槽 Web 连接：一次配对/预置流程共用（停机或重启即整体废弃——证书与端口都锚定该槽该代）。
    public final class Connection: Sendable {
        public let webPort: Int
        /// 期望的服务端叶证书 DER（槽内 cacert.pem）；缺失 = 无法 pin（全部请求拒绝）。
        private let expectedCertificate: Data?
        private let session: URLSession

        private enum IdentityError: Error {
            case mismatch
        }

        /// - Parameter certURL: 槽内受管证书路径（credentials/cacert.pem）。
        public init(certURL: URL?, webPort: Int) {
            self.webPort = webPort
            if let certURL, let pem = try? String(contentsOf: certURL, encoding: .utf8) {
                self.expectedCertificate = InstanceWebAPI.derCertificateData(fromPEM: pem)
            } else {
                self.expectedCertificate = nil
            }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 5
            self.session = URLSession(configuration: config, delegate: PinnedTrustDelegate(expected: expectedCertificate), delegateQueue: nil)
        }

        /// 槽内证书不可用（缺失/损坏）——该连接整体不可用，一切请求都不该发起。
        public var isPinned: Bool { expectedCertificate != nil }

        /// 仅允许 loopback HTTPS 目标（TLS pin 之外的第二道门）。
        static func isLoopbackTarget(_ url: URL) -> Bool {
            guard url.scheme == "https" else { return false }
            let host = url.host ?? ""
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }

        func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url, Self.isLoopbackTarget(url), isPinned else {
                throw InstanceWebAPIError.identityMismatch
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw InstanceWebAPIError.http(0, "")
            }
            return (data, http)
        }

    }

    /// 逐槽 pin 信任代理：叶证书与槽内受管证书逐字节比对；不匹配即取消（请求失败，不发凭据）。
    private final class PinnedTrustDelegate: NSObject, URLSessionDelegate {
        private let expected: Data?

        init(expected: Data?) {
            self.expected = expected
            super.init()
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
               let leaf = chain.first,
               let leafData = SecCertificateCopyData(leaf) as Data?,
               InstanceWebAPI.matchesExpectedCertificate(leafData, expected: expected) {
                // 证书匹配即采信；不追加系统链校验（受管自签 CA 本就不在系统链内）
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            InstanceWebAPI.log.error("Web UI 服务端证书与本槽受管证书不符，取消请求")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }

        /// 不跟随重定向：302 由调用方按响应状态解读（/welcome = 凭据为空）。
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// GET /api/pin（不带凭据）：401 = 已设凭据；302 → /welcome = 凭据为空；其余 = 离线。
    public static func probeWebUI(connection: Connection) async -> ProbeResult {
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/pin") else { return .offline }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        do {
            let (_, http) = try await connection.data(request)
            if http.statusCode == 401 { return .configured }
            if (300..<400).contains(http.statusCode) || http.url?.path == "/welcome" { return .empty }
            return .offline
        } catch {
            return .offline
        }
    }

    /// 预置凭据（D4）：等待 web 就绪（timeout 内），凭据为空则 POST /api/password 写入随机凭据并落盘。
    /// credentialsURL 为槽内凭据副本路径（实例 credentials/webui.json）。
    /// 返回：已预置凭据（含本次预置）；nil = 用户已自设凭据（无副本但 401）或超时离线 → 降级走 Web UI。
    public static func provisionCredentialsIfNeeded(connection: Connection, credentialsURL: URL, timeout: TimeInterval = 12) async -> Credentials? {
        if let existing = loadCredentials(from: credentialsURL) {
            return existing
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch await probeWebUI(connection: connection) {
            case .configured:
                return nil   // 用户已自设凭据 → 降级
            case .empty:
                let credentials = generateCredentials()
                if await setPassword(connection: connection, credentials: credentials) {
                    try? saveCredentials(credentials, to: credentialsURL)
                    return credentials
                }
            case .offline:
                break
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }

    static func setPassword(connection: Connection, credentials: Credentials) async -> Bool {
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/password") else { return false }
        let body: [String: String] = [
            "currentUsername": "",
            "currentPassword": "",
            "newUsername": credentials.username,
            "newPassword": credentials.password,
            "confirmNewPassword": credentials.password,
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        request.timeoutInterval = 5
        do {
            let (_, http) = try await connection.data(request)
            return http.statusCode == 200
        } catch {
            return false
        }
    }

    /// 待配对设备列表。凭据缺失抛 noCredentials。
    public static func pendingPairings(connection: Connection, credentials: Credentials?) async throws -> [PendingPairing] {
        guard let credentials else { throw InstanceWebAPIError.noCredentials }
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/pin") else {
            throw InstanceWebAPIError.http(0, "")
        }
        let (data, http) = try await connection.data(makeRequest("GET", url, credentials: credentials))
        guard http.statusCode == 200 else {
            log.error("待配对列表请求失败：HTTP \(http.statusCode) \(String(data: data, encoding: .utf8)?.prefix(120) ?? "", privacy: .public)")
            throw InstanceWebAPIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        let pairings = parsePendingPairings(data)
        log.info("待配对设备 \(pairings.count) 个：\(pairings.map { "\($0.name)@\($0.address)" }.joined(separator: ", "), privacy: .public)")
        return pairings
    }

    /// 取消待配对会话（配对失败后清理残留）。
    public static func cancelPairing(connection: Connection, credentials: Credentials, pairingID: String) async throws {
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/pin") else {
            throw InstanceWebAPIError.http(0, "")
        }
        var request = makeRequest("DELETE", url, credentials: credentials)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["pairing_id": pairingID])
        let (data, http) = try await connection.data(request)
        guard http.statusCode == 200 else {
            log.error("取消配对失败：HTTP \(http.statusCode) \(String(data: data, encoding: .utf8)?.prefix(120) ?? "", privacy: .public)")
            throw InstanceWebAPIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        log.info("已取消配对会话 \(pairingID, privacy: .public)")
    }

    /// 提交 PIN。Sunshine 的 POST /api/pin 会阻塞到客户端三步握手（challenge → secret）完成才返回，
    /// 响应体 {"status": true|false} 即最终配对结果；请求超时需盖过服务端 ping_timeout（默认 30s）。
    public static func submitPin(connection: Connection, credentials: Credentials, pairingID: String, name: String, pin: String) async throws -> Bool {
        log.info("PIN 提交：pairing_id=\(pairingID, privacy: .public) name=\(name, privacy: .public) pin=\(pin, privacy: .public)")
        guard isValidPin(pin) else { throw InstanceWebAPIError.invalidPin }
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/pin") else {
            throw InstanceWebAPIError.http(0, "")
        }
        let body: [String: String] = ["name": name, "pairing_id": pairingID, "pin": pin]
        var request = makeRequest("POST", url, credentials: credentials)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 35
        request.httpBody = try? JSONEncoder().encode(body)
        let (data, http) = try await connection.data(request)
        let responseText = String(data: data, encoding: .utf8) ?? ""
        log.info("PIN 提交响应：HTTP \(http.statusCode) \(responseText.prefix(200), privacy: .public)")
        guard http.statusCode == 200 else {
            throw InstanceWebAPIError.http(http.statusCode, responseText)
        }
        // 响应体严格解析：status == true 才算成功（status 由服务端阻塞语义给出，即最终结果）
        struct Body: Decodable { let status: Bool? }
        if let body = try? JSONDecoder().decode(Body.self, from: data), let status = body.status {
            log.info("PIN 配对结果：\(status)")
            return status
        }
        // 响应无 status 字段（异常形态）：以 /api/clients/list 是否出现该设备为权威判定
        // （配对会话在成功与失败时都会被移出待配对列表，不能用"会话消失"推断成功）
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            if await isClientPaired(connection: connection, credentials: credentials, name: name) {
                log.info("已配对设备列表出现 \(name, privacy: .public)，判定成功")
                return true
            }
        }
        log.error("已配对设备列表未出现 \(name, privacy: .public)，判定失败")
        return false
    }

    /// 已配对设备名列表（GET /api/clients/list → {"named_certs": [{"name", "uuid", "enabled"}]}）。
    public static func pairedClientNames(connection: Connection, credentials: Credentials) async throws -> [String] {
        guard let url = URL(string: "https://localhost:\(connection.webPort)/api/clients/list") else {
            throw InstanceWebAPIError.http(0, "")
        }
        let (data, http) = try await connection.data(makeRequest("GET", url, credentials: credentials))
        guard http.statusCode == 200 else {
            throw InstanceWebAPIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return parseClientNames(data)
    }

    /// 解析 /api/clients/list 响应，返回已配对设备名。
    public static func parseClientNames(_ data: Data) -> [String] {
        struct Client: Decodable { let name: String? }
        struct Wrapper: Decodable { let namedCerts: [Client]? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let clients = (try? decoder.decode(Wrapper.self, from: data))?.namedCerts ?? []
        return clients.compactMap(\.name)
    }

    private static func isClientPaired(connection: Connection, credentials: Credentials, name: String) async -> Bool {
        (try? await pairedClientNames(connection: connection, credentials: credentials))?.contains(name) ?? false
    }

    // MARK: - 私有

    private static func makeRequest(_ method: String, _ url: URL, credentials: Credentials?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let credentials {
            request.setValue(basicAuthHeader(credentials), forHTTPHeaderField: "Authorization")
        }
        return request
    }
}
