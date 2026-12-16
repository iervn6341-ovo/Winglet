import Foundation
import Network
import Crypto

public enum OAuthProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case google, dropbox, microsoft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .google: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .microsoft: return "OneDrive（Microsoft）"
        }
    }

    var authorizationEndpoint: URL {
        switch self {
        case .google: return URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        case .dropbox: return URL(string: "https://www.dropbox.com/oauth2/authorize")!
        case .microsoft: return URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize")!
        }
    }

    var tokenEndpoint: URL {
        switch self {
        case .google: return URL(string: "https://oauth2.googleapis.com/token")!
        case .dropbox: return URL(string: "https://api.dropboxapi.com/oauth2/token")!
        case .microsoft: return URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")!
        }
    }

    var scopes: [String] {
        switch self {
        case .google: return ["https://www.googleapis.com/auth/drive"]
        case .dropbox: return []
        case .microsoft: return ["Files.ReadWrite.All", "User.Read", "offline_access"]
        }
    }

    /// Extra provider-specific authorization parameters (offline access / refresh tokens).
    var extraAuthorizationParameters: [String: String] {
        switch self {
        case .google: return ["access_type": "offline", "prompt": "consent"]
        case .dropbox: return ["token_access_type": "offline"]
        case .microsoft: return ["prompt": "select_account"]
        }
    }

    /// Where developers register their own app to obtain a client id.
    public var developerConsoleURL: URL {
        switch self {
        case .google: return URL(string: "https://console.cloud.google.com/apis/credentials")!
        case .dropbox: return URL(string: "https://www.dropbox.com/developers/apps")!
        case .microsoft: return URL(string: "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade")!
        }
    }

    public var setupHint: String {
        switch self {
        case .google: return "建立「電腦版應用程式」類型的 OAuth 用戶端，並啟用 Google Drive API。Google 的電腦版用戶端也需要填入用戶端密鑰。"
        case .dropbox: return "建立 Scoped access 的 App，開啟 files.content.read / write 與 account_info.read 權限，並把下方重新導向 URI 加入 Redirect URIs。"
        case .microsoft: return "註冊應用程式（任何組織目錄與個人 Microsoft 帳戶），平台選「行動與桌面應用程式」，重新導向 URI 填入 http://localhost。不需要用戶端密鑰。"
        }
    }
}

/// Client registration for one provider. The client secret is optional (PKCE public clients).
public struct OAuthAppConfig: Codable, Equatable, Sendable {
    public var clientID: String
    public var clientSecret: String
    public var redirectPort: Int

    public init(clientID: String = "", clientSecret: String = "", redirectPort: Int = 8239) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectPort = redirectPort
    }

    public var redirectURI: String { "http://localhost:\(redirectPort)/oauth2callback" }
    public var isConfigured: Bool { !clientID.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Persists client ids in UserDefaults and client secrets in the Keychain.
public final class OAuthAppConfigStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let secrets: SecretStore

    public init(defaults: UserDefaults = .standard, secrets: SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public func config(for provider: OAuthProvider) -> OAuthAppConfig {
        let id = defaults.string(forKey: "oauth.\(provider.rawValue).clientID") ?? ""
        let port = defaults.integer(forKey: "oauth.\(provider.rawValue).port")
        let secret = secrets.read("oauth-client.\(provider.rawValue)").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return OAuthAppConfig(clientID: id, clientSecret: secret, redirectPort: port == 0 ? 8239 : port)
    }

    public func save(_ config: OAuthAppConfig, for provider: OAuthProvider) {
        defaults.set(config.clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth.\(provider.rawValue).clientID")
        defaults.set(config.redirectPort, forKey: "oauth.\(provider.rawValue).port")
        let secret = config.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        secrets.write("oauth-client.\(provider.rawValue)", secret.isEmpty ? nil : Data(secret.utf8))
    }
}

public struct OAuthToken: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow < 60
    }
}

struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Double?
}

public enum PKCE {
    public static func verifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Holds and refreshes the token for one account. Serialises refreshes.
public actor OAuthSession {
    public let provider: OAuthProvider
    let accountID: UUID
    let config: OAuthAppConfig
    let secrets: SecretStore
    private var refreshTask: Task<OAuthToken, Error>?

    public init(provider: OAuthProvider, accountID: UUID, config: OAuthAppConfig, secrets: SecretStore) {
        self.provider = provider
        self.accountID = accountID
        self.config = config
        self.secrets = secrets
    }

    private var key: String { "\(accountID.uuidString).oauth" }

    var storedToken: OAuthToken? {
        secrets.read(key).flatMap { try? JSONDecoder().decode(OAuthToken.self, from: $0) }
    }

    func store(_ token: OAuthToken) {
        secrets.write(key, try? JSONEncoder().encode(token))
    }

    /// A valid access token, refreshing it when it expired (or when `forceRefresh`).
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let token = storedToken else { throw DuckError.authenticationFailed("此帳號尚未登入，請在帳號設定中重新登入。") }
        if !forceRefresh && !token.isExpired { return token.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }
        guard let refresh = token.refreshToken else {
            throw DuckError.authenticationFailed("存取權杖已過期，請重新登入。")
        }
        let task = Task { try await OAuthFlow.exchange(provider: provider, config: config,
                                                       parameters: ["grant_type": "refresh_token", "refresh_token": refresh]) }
        refreshTask = task
        defer { refreshTask = nil }
        var newToken = try await task.value
        if newToken.refreshToken == nil { newToken.refreshToken = refresh }
        store(newToken)
        return newToken.accessToken
    }
}

/// Authorization-code flow with PKCE and a loopback redirect (RFC 8252).
public enum OAuthFlow {
    /// Opens the browser via `openURL`, waits for the redirect, exchanges the code and stores the token.
    public static func authorize(provider: OAuthProvider, config: OAuthAppConfig, accountID: UUID,
                                 secrets: SecretStore, openURL: @escaping @Sendable (URL) -> Void) async throws {
        guard config.isConfigured else {
            throw DuckError.missingConfiguration("尚未設定 \(provider.displayName) 的 OAuth 用戶端 ID，請到「設定 › 雲端服務」填寫。")
        }
        let verifier = PKCE.verifier()
        let state = UUID().uuidString
        var components = URLComponents(url: provider.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "client_id", value: config.clientID),
                     URLQueryItem(name: "redirect_uri", value: config.redirectURI),
                     URLQueryItem(name: "response_type", value: "code"),
                     URLQueryItem(name: "state", value: state),
                     URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
                     URLQueryItem(name: "code_challenge_method", value: "S256")]
        if !provider.scopes.isEmpty { items.append(URLQueryItem(name: "scope", value: provider.scopes.joined(separator: " "))) }
        for (k, v) in provider.extraAuthorizationParameters.sorted(by: { $0.key < $1.key }) {
            items.append(URLQueryItem(name: k, value: v))
        }
        components.queryItems = items

        let server = LoopbackServer(port: UInt16(config.redirectPort), expectedState: state)
        try server.start()
        defer { server.stop() }
        openURL(components.url!)
        let code = try await server.waitForCode(timeout: 300)
        var token = try await exchange(provider: provider, config: config,
                                       parameters: ["grant_type": "authorization_code", "code": code,
                                                    "redirect_uri": config.redirectURI, "code_verifier": verifier])
        if token.refreshToken == nil, let old = OAuthSession(provider: provider, accountID: accountID, config: config, secrets: secrets).storedTokenSync {
            token.refreshToken = old.refreshToken
        }
        secrets.write("\(accountID.uuidString).oauth", try JSONEncoder().encode(token))
    }

    static func exchange(provider: OAuthProvider, config: OAuthAppConfig, parameters: [String: String]) async throws -> OAuthToken {
        var request = URLRequest(url: provider.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = parameters
        form["client_id"] = config.clientID
        if !config.clientSecret.isEmpty { form["client_secret"] = config.clientSecret }
        if provider == .microsoft, form["scope"] == nil { form["scope"] = provider.scopes.joined(separator: " ") }
        request.httpBody = formEncode(form).data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw DuckError.authenticationFailed(String(data: data, encoding: .utf8) ?? "HTTP \(status)")
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        return OAuthToken(accessToken: decoded.access_token, refreshToken: decoded.refresh_token,
                          expiresAt: decoded.expires_in.map { Date().addingTimeInterval($0) })
    }

    static func formEncode(_ values: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return values.sorted(by: { $0.key < $1.key }).map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
    }
}

extension OAuthSession {
    nonisolated var storedTokenSync: OAuthToken? {
        secrets.read("\(accountID.uuidString).oauth").flatMap { try? JSONDecoder().decode(OAuthToken.self, from: $0) }
    }
}

/// Minimal one-shot HTTP server on localhost that captures `?code=&state=`.
final class LoopbackServer: @unchecked Sendable {
    private let port: UInt16
    private let expectedState: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "oauth.loopback")
    private var continuation: CheckedContinuation<String, Error>?
    private var result: Result<String, Error>?
    private let lock = NSLock()

    init(port: UInt16, expectedState: String) {
        self.port = port
        self.expectedState = expectedState
    }

    func start() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw DuckError.missingConfiguration("連接埠無效") }
        let listener: NWListener
        do {
            listener = try NWListener(using: params, on: nwPort)
        } catch {
            throw DuckError.missingConfiguration("無法在連接埠 \(port) 等待登入結果：\(error.localizedDescription)")
        }
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func waitForCode(timeout: TimeInterval) async throws -> String {
        let timer = Task { [weak self] in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.finish(.failure(DuckError.authenticationFailed("等待瀏覽器登入逾時。")))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if let result {
                    lock.unlock()
                    cont.resume(with: result)
                } else {
                    continuation = cont
                    lock.unlock()
                }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(DuckError.cancelled))
        }
    }

    private func finish(_ value: Result<String, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: value)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let outcome = Self.parse(request: request, expectedState: self.expectedState)
            let body: String
            switch outcome {
            case .success?: body = "登入完成，可以關閉這個分頁並回到 Cyberduck。"
            case .failure(let e)?: body = "登入失敗：\(e.localizedDescription)"
            case nil: body = "等待登入中…"
            }
            let html = "<!doctype html><meta charset=utf-8><title>Cyberduck</title><body style=\"font:15px -apple-system;padding:40px\">\(body)</body>"
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if let outcome { self.finish(outcome) }
        }
    }

    /// Parses the request line. Returns nil for unrelated requests such as /favicon.ico.
    static func parse(request: String, expectedState: String) -> Result<String, Error>? {
        guard let line = request.split(separator: "\r\n").first ?? request.split(separator: "\n").first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let url = URLComponents(string: "http://localhost" + parts[1]),
              url.path == "/oauth2callback" else { return nil }
        let q = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if let error = q["error"] {
            return .failure(DuckError.authenticationFailed(q["error_description"] ?? error))
        }
        guard q["state"] == expectedState else { return .failure(DuckError.authenticationFailed("state 參數不符，已拒絕。")) }
        guard let code = q["code"], !code.isEmpty else { return .failure(DuckError.authenticationFailed("缺少授權碼。")) }
        return .success(code)
    }
}
