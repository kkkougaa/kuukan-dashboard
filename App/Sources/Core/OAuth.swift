import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// 열쇠고리에 문자열 하나를 넣고 빼는 작은 도우미.
enum Keychain {
    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// 한 서비스의 접속 정보(토큰). 열쇠고리에 묶어서 저장한다.
struct OAuthTokens: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date

    var isFresh: Bool { expiresAt.timeIntervalSinceNow > 60 }
}

enum OAuthError: LocalizedError {
    case notConfigured, cancelled, badResponse(String), notSignedIn

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "설정에서 앱 아이디를 먼저 넣어줘."
        case .cancelled: return "로그인을 취소했어."
        case .badResponse(let s): return "서버 응답이 이상해: \(s)"
        case .notSignedIn: return "아직 로그인하지 않았어."
        }
    }
}

/// 코드 교환 방식(비밀값 없이 쓰는 방식)의 로그인. 스포티파이와 마이크로소프트가 같이 쓴다.
struct OAuthConfig {
    var name: String            // 열쇠고리 이름
    var authorizeURL: URL
    var tokenURL: URL
    var clientID: String
    var redirectURI: String
    var scopes: [String]
    var extraAuthorizeParams: [String: String] = [:]
    var sendScopeOnRefresh = false
}

/// 로그인 창을 띄울 창을 알려주는 도우미.
final class AuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    let window: UIWindow
    init(window: UIWindow) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}

@MainActor
final class OAuthClient {
    let config: OAuthConfig
    private var session: ASWebAuthenticationSession?
    private var anchor: AuthAnchor?

    init(config: OAuthConfig) {
        // 붙여 넣을 때 딸려 온 띄어쓰기·줄바꿈이 있으면 로그인 페이지가 오류를 낸다.
        var c = config
        c.clientID = c.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.config = c
    }

    var tokens: OAuthTokens? {
        get {
            guard let s = Keychain.get("kuukan.\(config.name)"), let d = s.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(OAuthTokens.self, from: d)
        }
        set {
            let s = newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
            Keychain.set(s, for: "kuukan.\(config.name)")
        }
    }

    var isSignedIn: Bool { tokens != nil }

    func signOut() { tokens = nil }

    private static func keyWindow() -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first ?? UIWindow()
    }

    func signIn() async throws {
        guard !config.clientID.isEmpty else { throw OAuthError.notConfigured }
        let verifier = Self.randomString(64)
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomString(16)

        var comps = URLComponents(url: config.authorizeURL, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " "))
        ]
        for (k, v) in config.extraAuthorizeParams { items.append(URLQueryItem(name: k, value: v)) }
        comps.queryItems = items

        let redirect = URL(string: config.redirectURI)
        let anchor = AuthAnchor(window: Self.keyWindow())
        self.anchor = anchor

        // 돌아올 주소가 http://127.0.0.1:포트/경로 면 앱 안 수신기로 받는다.
        var server: LoopbackServer?
        if redirect?.scheme == "http", redirect?.host == "127.0.0.1", let port = redirect?.port {
            server = try LoopbackServer(port: UInt16(port), path: redirect?.path.isEmpty == false ? redirect!.path : "/")
        }
        defer { server?.stop() }

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            var done = false
            func finish(_ r: Result<URL, Error>) {
                guard !done else { return }
                done = true
                cont.resume(with: r)
            }
            // 루프백일 때는 브라우저가 앱 주소로 돌아오지 않으니, 아무도 쓰지 않는 이름을 넘겨 둔다.
            let scheme = server == nil ? (redirect?.scheme ?? "kuukan") : "kuukan-unused"
            let s = ASWebAuthenticationSession(url: comps.url!, callbackURLScheme: scheme) { url, error in
                if let url { finish(.success(url)) } else {
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    finish(.failure(cancelled ? OAuthError.cancelled : (error ?? OAuthError.cancelled)))
                }
            }
            s.presentationContextProvider = anchor
            s.prefersEphemeralWebBrowserSession = false
            self.session = s
            server?.start { url in
                finish(.success(url))
                // 완료 안내가 잠깐 보이게 한 뒤 로그인 창을 닫는다.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { s.cancel() }
            }
            s.start()
        }

        let q = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard q.first(where: { $0.name == "state" })?.value == state,
              let code = q.first(where: { $0.name == "code" })?.value else {
            let err = q.first(where: { $0.name == "error_description" })?.value
                ?? q.first(where: { $0.name == "error" })?.value ?? "코드 없음"
            throw OAuthError.badResponse(err)
        }
        try await requestToken([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": config.redirectURI,
            "client_id": config.clientID,
            "code_verifier": verifier
        ])
    }

    /// 쓸 수 있는 토큰을 돌려준다. 만료가 가까우면 새로 받는다.
    func validAccessToken() async throws -> String {
        guard let t = tokens else { throw OAuthError.notSignedIn }
        if t.isFresh { return t.accessToken }
        guard let refresh = t.refreshToken else { throw OAuthError.notSignedIn }
        var params = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": config.clientID
        ]
        if config.sendScopeOnRefresh { params["scope"] = config.scopes.joined(separator: " ") }
        try await requestToken(params)
        guard let fresh = tokens else { throw OAuthError.notSignedIn }
        return fresh.accessToken
    }

    private func requestToken(_ params: [String: String]) async throws {
        var req = URLRequest(url: config.tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params.map { "\($0.key)=\(Self.formEncode($0.value))" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        struct R: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double? }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let r = try? JSONDecoder().decode(R.self, from: data) else {
            if params["grant_type"] == "refresh_token" { tokens = nil }
            throw OAuthError.badResponse(String(data: data, encoding: .utf8) ?? "")
        }
        tokens = OAuthTokens(accessToken: r.access_token,
                             refreshToken: r.refresh_token ?? tokens?.refreshToken,
                             expiresAt: Date().addingTimeInterval(r.expires_in ?? 3600))
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func randomString(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return String(base64url(Data(bytes)).prefix(n))
    }

    private static func base64url(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
