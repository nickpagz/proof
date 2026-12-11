import Foundation

/// Where CloudUp lives and how Proof identifies itself to it. Proof is a public OAuth client: it
/// signs in with PKCE alone, so its app ID is all it needs and none of it is secret.
enum CloudUpConfig {
    /// The API's address. `PROOF_CLOUDUP_API` points it at a test or staging server.
    static var apiBase: URL {
        if let raw = ProcessInfo.processInfo.environment["PROOF_CLOUDUP_API"], let url = URL(string: raw) { return apiBase(for: url) }
        return URL(string: "https://api.cloudup.com")!
    }

    /// `PROOF_CLOUDUP_API` used to name the original API, which ended in `/1`; the version
    /// segment is dropped so those settings keep working.
    static func apiBase(for url: URL) -> URL {
        url.lastPathComponent == "1" ? url.deletingLastPathComponent() : url
    }

    /// The sign-in server. `PROOF_CLOUDUP_AUTH` overrides it for a test server.
    static var authBase: URL {
        if let raw = ProcessInfo.processInfo.environment["PROOF_CLOUDUP_AUTH"], let url = URL(string: raw) { return url }
        return authBase(for: apiBase)
    }

    /// api.cloudup.com signs in at auth.cloudup.com: the sign-in server is the API host's `auth.`
    /// sibling. Any other host, such as a local test server, signs in where its API is.
    static func authBase(for api: URL) -> URL {
        guard var components = URLComponents(url: api, resolvingAgainstBaseURL: false),
              let host = components.host, host.hasPrefix("api.") else { return api }
        components.host = "auth." + host.dropFirst("api.".count)
        components.path = ""
        return components.url ?? api
    }

    /// WordPress.com sign-in listens on 52632 and Loominate on 52631.
    static let callbackPort: UInt16 = 52633
    /// Must match the redirect URL registered on the CloudUp OAuth app, byte for byte.
    static let redirectURI = "http://127.0.0.1:52633/callback"

    /// The app CloudUp has registered for Proof.
    static let defaultClientID = "proof"

    /// Against a test or staging server (`PROOF_CLOUDUP_API`) the app can come from the
    /// environment, since each CloudUp server has its own registered apps.
    static var clientID: String { testValue("PROOF_CLOUDUP_CLIENT_ID") ?? defaultClientID }

    // MARK: Plumbing

    private static func testValue(_ name: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        guard env["PROOF_CLOUDUP_API"] != nil, let value = env[name], !value.isEmpty else { return nil }
        return value
    }
}
