import AppKit
import CryptoKit
import Foundation
import Security

/// The rebuilt Cloudup's access and refresh tokens, kept in the Keychain as one entry.
struct CloudupTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?

    private static let keychainAccount = "oauth"

    /// Good for at least another minute. A token without an expiry is used until refused.
    func isFresh(at now: Date = Date()) -> Bool {
        expiresAt.map { $0.timeIntervalSince(now) > 60 } ?? true
    }

    /// `PROOF_CLOUDUP_API` with `PROOF_CLOUDUP_TOKEN` is a test server's token, which never
    /// touches the Keychain and is never renewed.
    static var testToken: String? {
        let env = ProcessInfo.processInfo.environment
        guard env["PROOF_CLOUDUP_API"] != nil, let token = env["PROOF_CLOUDUP_TOKEN"], !token.isEmpty else { return nil }
        return token
    }

    static func load() -> CloudupTokens? {
        if let testToken { return CloudupTokens(accessToken: testToken, refreshToken: nil, expiresAt: nil) }
        guard let raw = Keychain.load(service: CloudupProvider.keychainService, account: keychainAccount) else { return nil }
        return try? JSONDecoder().decode(CloudupTokens.self, from: Data(raw.utf8))
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        try Keychain.save(String(decoding: data, as: UTF8.self), service: CloudupProvider.keychainService, account: Self.keychainAccount)
    }

    static func delete() {
        Keychain.delete(service: CloudupProvider.keychainService, account: keychainAccount)
    }
}

/// Hands out a usable access token and renews it once however many uploads ask at the same time:
/// Cloudup replaces the refresh token on each use, so two renewals in parallel would sign the
/// user out.
actor CloudupTokenStore {
    static let shared = CloudupTokenStore()
    private var renewal: Task<CloudupTokens, Error>?

    /// The saved token, renewed first when it is about to expire.
    func current() async throws -> CloudupTokens {
        guard let tokens = CloudupTokens.load() else { throw ShareError.notConfigured("Sign in to Cloudup in Settings → Sharing.") }
        return tokens.isFresh() ? tokens : try await renew(tokens)
    }

    /// Call when Cloudup refused `rejected`. Returns a newer token, which another upload may
    /// already have fetched.
    func replacement(for rejected: String) async throws -> CloudupTokens {
        guard let tokens = CloudupTokens.load() else { throw CloudupAuth.expired }
        return tokens.accessToken == rejected ? try await renew(tokens) : tokens
    }

    private func renew(_ tokens: CloudupTokens) async throws -> CloudupTokens {
        if let renewal { return try await renewal.value }
        guard CloudupTokens.testToken == nil, let refreshToken = tokens.refreshToken else { throw CloudupAuth.expired }
        let task = Task { () throws -> CloudupTokens in
            let renewed = try await CloudupAuth.refresh(refreshToken)
            try renewed.save()
            return renewed
        }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }
}

/// The rebuilt Cloudup's OAuth2 authorization-code flow with PKCE and a loopback redirect.
enum CloudupAuth {
    static let expired = ShareError.badCredentials("Cloudup no longer accepts the saved sign-in. Sign in again in Settings → Sharing.")

    struct PKCE {
        let verifier: String
        let challenge: String

        static func make() -> PKCE {
            let verifier = CloudupAuth.randomURLSafe(bytes: 48)
            return PKCE(verifier: verifier, challenge: CloudupAuth.challenge(for: verifier))
        }
    }

    /// The S256 challenge for a verifier (RFC 7636).
    static func challenge(for verifier: String) -> String {
        urlSafe(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomURLSafe(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return urlSafe(Data(bytes))
    }

    private static func urlSafe(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// No scope is requested: Cloudup then grants everything the registered app is allowed.
    static func authorizeURL(state: String, challenge: String) -> URL {
        let items: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", CloudupConfig.clientID),
            ("redirect_uri", CloudupConfig.redirectURI),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
            ("state", state),
        ]
        var components = URLComponents(url: CloudupConfig.authBase.appending(path: "auth"), resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = FormEncoding.encode(items)
        return components.url!
    }

    /// Runs the whole flow: listener, browser, callback, token exchange, account lookup, storage.
    static func signIn(openBrowser: Bool = true, timeout: Duration = .seconds(300)) async throws -> CloudupAccount {
        guard CloudupConfig.isConfigured else {
            throw ShareError.notConfigured("This build has no Cloudup app ID and secret, so browser sign-in is unavailable. Add them to .secrets/cloudup.env and rebuild (see docs/DEVELOPMENT.md).")
        }
        let state = randomURLSafe(bytes: 32)
        let pkce = PKCE.make()
        let server = LoopbackServer(port: CloudupConfig.callbackPort)
        try server.start()
        let url = authorizeURL(state: state, challenge: pkce.challenge)
        Log.note("Cloudup sign-in: \(url.absoluteString)")
        if openBrowser {
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }

        let callback: LoopbackServer.Callback
        do {
            callback = try await server.waitForCallback(timeout: timeout)
        } catch {
            server.cancel()
            throw describe(error)
        }
        if let error = callback.error {
            throw ShareError.badCredentials(error == "access_denied" ? "Sign-in was cancelled in the browser."
                                            : "Cloudup sign-in failed: \(callback.errorDescription ?? error)")
        }
        guard callback.state == state, let code = callback.code, !code.isEmpty else {
            throw ShareError.unexpected("the browser came back without a valid sign-in. Try again.")
        }

        let tokens = try await token([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("code_verifier", pkce.verifier),
            ("redirect_uri", CloudupConfig.redirectURI),
        ])
        let user = try await fetchUser(accessToken: tokens.accessToken)
        let previous = CloudupAccount.load()
        var account = previous ?? CloudupAccount(username: user.username, displayName: user.displayName)
        // The original API's password is of no further use; don't keep it around.
        if let previous, previous.api == .legacy {
            Keychain.delete(service: CloudupProvider.keychainService, account: previous.username)
        }
        account.username = user.username
        account.displayName = user.displayName
        account.api = .modern
        try tokens.save()
        account.save()
        Log.note("signed in to Cloudup as \(user.username) (browser sign-in)")
        return account
    }

    static func refresh(_ refreshToken: String) async throws -> CloudupTokens {
        do {
            return try await token([("grant_type", "refresh_token"), ("refresh_token", refreshToken)])
        } catch ShareError.badCredentials {
            throw expired
        }
    }

    /// POST /oauth/token with the app's ID and secret added.
    private static func token(_ parameters: [(String, String)]) async throws -> CloudupTokens {
        var request = URLRequest(url: CloudupConfig.authBase.appending(path: "oauth/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let pairs = parameters + [("client_id", CloudupConfig.clientID), ("client_secret", CloudupConfig.clientSecret ?? "")]
        request.httpBody = Data(FormEncoding.encode(pairs).utf8)
        let (data, response) = try await HTTP.send(request)
        switch response.statusCode {
        case 200..<300: break
        case 400, 401, 403: throw ShareError.badCredentials("Cloudup sign-in failed: \(HTTP.message(from: data, status: response.statusCode))")
        default: throw ShareError.server("Cloudup sign-in failed: \(HTTP.message(from: data, status: response.statusCode))")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let access = object["access_token"] as? String, !access.isEmpty else {
            throw ShareError.unexpected("Cloudup's sign-in reply had no access token")
        }
        let lifetime = (object["expires_in"] as? NSNumber)?.doubleValue
        return CloudupTokens(accessToken: access, refreshToken: object["refresh_token"] as? String,
                             expiresAt: lifetime.map { Date().addingTimeInterval($0) })
    }

    private static func fetchUser(accessToken: String) async throws -> (username: String, displayName: String) {
        var request = URLRequest(url: CloudupConfig.modernBase.appending(path: "users"))
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await HTTP.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw ShareError.server("Cloudup account lookup failed: \(HTTP.message(from: data, status: response.statusCode))")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let username = (object["username"] as? String) ?? (object["email"] as? String) ?? "Cloudup"
        let name = (object["name"] as? String) ?? (object["display_name"] as? String) ?? ""
        return (username, name.isEmpty ? username : name)
    }

    /// The loopback listener reports in WordPress.com's terms; say the same things about Cloudup.
    private static func describe(_ error: Error) -> Error {
        switch error as? WPComError {
        case .portInUse:
            return ShareError.server("Port \(CloudupConfig.callbackPort) is in use, so the sign-in callback cannot be received. Quit whatever holds it (lsof -i :\(CloudupConfig.callbackPort)) and try again.")
        case .some(let other):
            return ShareError.server(other.localizedDescription)
        case nil:
            return error
        }
    }
}
