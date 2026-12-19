import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

struct GoogleOAuthTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var accountEmail: String?
}

enum GoogleAuthError: LocalizedError {
    case missingClientId
    case invalidAuthURL
    case cancelled
    case missingAuthCode
    case notAuthenticated
    case tokenExchangeFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingClientId:
            return "Vui lòng nhập Google OAuth Client ID (loại iOS) trong mục Cài đặt Google Drive."
        case .invalidAuthURL:
            return "Không tạo được đường dẫn xác thực Google OAuth."
        case .cancelled:
            return "Đã huỷ đăng nhập Google."
        case .missingAuthCode:
            return "Google không trả về mã xác thực (authorization code)."
        case .notAuthenticated:
            return "Chưa đăng nhập Google Drive. Vui lòng đăng nhập trong mục Cài đặt."
        case .tokenExchangeFailed(let detail):
            return "Lỗi xác thực Google OAuth: \(detail)"
        }
    }
}

@MainActor
final class GoogleOAuthService: NSObject, ObservableObject {
    static let shared = GoogleOAuthService()

    private static let tokensKey = "google_drive_oauth_tokens_v1"
    private static let clientIdKey = "google_drive_client_id_v1"
    private static let clientSecretKey = "google_drive_client_secret_v1"

    @Published var clientId: String {
        didSet {
            KeychainHelper.saveString(clientId.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIdKey)
        }
    }

    @Published var clientSecret: String {
        didSet {
            KeychainHelper.saveString(clientSecret.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientSecretKey)
        }
    }

    @Published private(set) var tokens: GoogleOAuthTokens?
    @Published private(set) var isAuthenticating: Bool = false

    private var activeAuthSession: ASWebAuthenticationSession?

    override private init() {
        self.clientId = KeychainHelper.loadString(forKey: Self.clientIdKey) ?? ""
        self.clientSecret = KeychainHelper.loadString(forKey: Self.clientSecretKey) ?? ""
        if let data = KeychainHelper.loadData(forKey: Self.tokensKey),
           let saved = try? JSONDecoder().decode(GoogleOAuthTokens.self, from: data) {
            self.tokens = saved
        }
        super.init()
    }

    var isSignedIn: Bool {
        tokens != nil
    }

    var signedInEmail: String {
        tokens?.accountEmail ?? "Đã kết nối Google Drive"
    }

    func callbackScheme(for rawClientId: String) -> String {
        let trimmed = rawClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        if trimmed.lowercased().hasSuffix(suffix) {
            let prefix = String(trimmed.dropLast(suffix.count))
            return "com.googleusercontent.apps.\(prefix)"
        }
        return "com.r3p.ipadsync"
    }

    func signOut() {
        tokens = nil
        KeychainHelper.delete(forKey: Self.tokensKey)
    }

    func resetToFactoryDefaults() {
        tokens = nil
        clientId = ""
        clientSecret = ""
        KeychainHelper.delete(forKey: Self.tokensKey)
        KeychainHelper.delete(forKey: Self.clientIdKey)
        KeychainHelper.delete(forKey: Self.clientSecretKey)
    }

    func importManualTokens(accessToken: String, refreshToken: String?) async throws {
        let cleanAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanAccess.isEmpty {
            var bundle = GoogleOAuthTokens(
                accessToken: cleanAccess,
                refreshToken: (cleanRefresh?.isEmpty == false) ? cleanRefresh : nil,
                expiresAt: Date().addingTimeInterval(3500),
                accountEmail: nil
            )
            bundle.accountEmail = try? await fetchUserEmail(accessToken: cleanAccess)
            persistTokens(bundle)
        } else if let refresh = cleanRefresh, !refresh.isEmpty {
            let temp = GoogleOAuthTokens(
                accessToken: "",
                refreshToken: refresh,
                expiresAt: .distantPast,
                accountEmail: nil
            )
            persistTokens(temp)
            _ = try await validAccessToken()
        } else {
            throw GoogleAuthError.tokenExchangeFailed("Vui lòng nhập Access Token hoặc Refresh Token.")
        }
    }

    func signInInteractive() async throws {
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            throw GoogleAuthError.missingClientId
        }

        isAuthenticating = true
        defer { isAuthenticating = false }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let scheme = callbackScheme(for: trimmedClientId)
        let redirectURI = "\(scheme):/oauth2redirect"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = comps.url else {
            throw GoogleAuthError.invalidAuthURL
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: scheme
            ) { url, error in
                if let error = error as? ASWebAuthenticationSessionError,
                   error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleAuthError.cancelled)
                    return
                }
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url = url else {
                    continuation.resume(throwing: GoogleAuthError.missingAuthCode)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeAuthSession = session
            session.start()
        }
        self.activeAuthSession = nil

        let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        if let err = cbComps?.queryItems?.first(where: { $0.name == "error" })?.value {
            throw GoogleAuthError.tokenExchangeFailed(err)
        }
        guard let code = cbComps?.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw GoogleAuthError.missingAuthCode
        }

        var tokenBundle = try await exchangeCodeForTokens(
            code: code,
            codeVerifier: verifier,
            redirectURI: redirectURI,
            clientId: trimmedClientId,
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        tokenBundle.accountEmail = try? await fetchUserEmail(accessToken: tokenBundle.accessToken)
        persistTokens(tokenBundle)
    }

    func validAccessToken() async throws -> String {
        guard let current = tokens else {
            throw GoogleAuthError.notAuthenticated
        }
        if !current.accessToken.isEmpty && Date().addingTimeInterval(90) < current.expiresAt {
            return current.accessToken
        }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            if !current.accessToken.isEmpty && Date() < current.expiresAt {
                return current.accessToken
            }
            throw GoogleAuthError.notAuthenticated
        }
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            throw GoogleAuthError.missingClientId
        }

        var refreshed = try await refreshAccessToken(
            refreshToken: refreshToken,
            clientId: trimmedClientId,
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if refreshed.accountEmail == nil {
            if let existingEmail = current.accountEmail {
                refreshed.accountEmail = existingEmail
            } else {
                refreshed.accountEmail = try? await fetchUserEmail(accessToken: refreshed.accessToken)
            }
        }
        persistTokens(refreshed)
        return refreshed.accessToken
    }

    private func persistTokens(_ newTokens: GoogleOAuthTokens) {
        self.tokens = newTokens
        if let data = try? JSONEncoder().encode(newTokens) {
            KeychainHelper.saveData(data, forKey: Self.tokensKey)
        }
    }

    private struct TokenEndpointResponse: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Int?
        let error: String?
        let error_description: String?
    }

    private func exchangeCodeForTokens(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        clientId: String,
        clientSecret: String
    ) async throws -> GoogleOAuthTokens {
        var params: [(String, String)] = [
            ("client_id", clientId),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI)
        ]
        if !clientSecret.isEmpty {
            params.append(("client_secret", clientSecret))
        }
        let resp = try await postTokenForm(params: params)
        guard let access = resp.access_token, !access.isEmpty else {
            throw GoogleAuthError.tokenExchangeFailed(resp.error_description ?? resp.error ?? "Không nhận được access_token")
        }
        return GoogleOAuthTokens(
            accessToken: access,
            refreshToken: resp.refresh_token,
            expiresAt: Date().addingTimeInterval(TimeInterval(resp.expires_in ?? 3599)),
            accountEmail: nil
        )
    }

    private func refreshAccessToken(
        refreshToken: String,
        clientId: String,
        clientSecret: String
    ) async throws -> GoogleOAuthTokens {
        var params: [(String, String)] = [
            ("client_id", clientId),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token")
        ]
        if !clientSecret.isEmpty {
            params.append(("client_secret", clientSecret))
        }
        let resp = try await postTokenForm(params: params)
        guard let access = resp.access_token, !access.isEmpty else {
            throw GoogleAuthError.tokenExchangeFailed(resp.error_description ?? resp.error ?? "Refresh token hết hạn hoặc không hợp lệ")
        }
        return GoogleOAuthTokens(
            accessToken: access,
            refreshToken: resp.refresh_token ?? refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(resp.expires_in ?? 3599)),
            accountEmail: tokens?.accountEmail
        )
    }

    private func postTokenForm(params: [(String, String)]) async throws -> TokenEndpointResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/")
        let bodyString = params.map { key, val in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = val.addingPercentEncoding(withAllowedCharacters: allowed) ?? val
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONDecoder().decode(TokenEndpointResponse.self, from: data)
    }

    private func fetchUserEmail(accessToken: String) async throws -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        struct AboutResponse: Decodable {
            struct UserInfo: Decodable {
                let emailAddress: String?
                let displayName: String?
            }
            let user: UserInfo?
        }
        let decoded = try JSONDecoder().decode(AboutResponse.self, from: data)
        return decoded.user?.emailAddress ?? decoded.user?.displayName
    }

    // MARK: - PKCE Helpers

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension GoogleOAuthService: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let keyWindow = scene.windows.first(where: \.isKeyWindow) {
                return keyWindow
            }
            if let firstWindow = scene.windows.first {
                return firstWindow
            }
        }
        return ASPresentationAnchor()
    }
}
