import XCTest
@testable import Proof

/// The pieces of CloudUp's sign-in and saved state that need no network.
final class CloudUpAPITests: XCTestCase {
    func testAPIBaseDropsTheOriginalAPIsVersion() {
        // PROOF_CLOUDUP_API used to name the original API, ending in /1.
        XCTAssertEqual(CloudUpConfig.apiBase(for: URL(string: "https://api.cloudup.com/1")!).appending(path: "streams").absoluteString,
                       "https://api.cloudup.com/streams")
        XCTAssertEqual(CloudUpConfig.apiBase(for: URL(string: "http://127.0.0.1:8765/cloudup/1")!).appending(path: "items/i1").absoluteString,
                       "http://127.0.0.1:8765/cloudup/items/i1")
        XCTAssertEqual(CloudUpConfig.apiBase(for: URL(string: "http://127.0.0.1:8765/cloudup")!).appending(path: "items/i1").absoluteString,
                       "http://127.0.0.1:8765/cloudup/items/i1")
        XCTAssertEqual(CloudUpConfig.apiBase(for: URL(string: "https://api.preview.cloudup.example")!).absoluteString,
                       "https://api.preview.cloudup.example")
    }

    func testSignInServerSitsBesideTheAPI() {
        XCTAssertEqual(CloudUpConfig.authBase(for: URL(string: "https://api.cloudup.com/")!).appending(path: "oauth/token").absoluteString,
                       "https://auth.cloudup.com/oauth/token")
        XCTAssertEqual(CloudUpConfig.authBase(for: URL(string: "https://api.preview.cloudup.example/")!).appending(path: "auth").absoluteString,
                       "https://auth.preview.cloudup.example/auth")
        // A test server signs in where its API is.
        XCTAssertEqual(CloudUpConfig.authBase(for: URL(string: "http://127.0.0.1:8765/cloudup/")!).absoluteString,
                       "http://127.0.0.1:8765/cloudup/")
    }

    func testPKCEChallengeMatchesTheRFCExample() {
        // RFC 7636, appendix B.
        XCTAssertEqual(CloudUpAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let pkce = CloudUpAuth.PKCE.make()
        XCTAssertEqual(pkce.challenge, CloudUpAuth.challenge(for: pkce.verifier))
        XCTAssertGreaterThanOrEqual(pkce.verifier.count, 43)
        XCTAssertNotEqual(pkce.verifier, CloudUpAuth.PKCE.make().verifier)
    }

    func testAuthorizeURLCarriesPKCEAndTheLoopbackRedirect() {
        let url = CloudUpAuth.authorizeURL(state: "s t", challenge: "abc")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.path, "/auth")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["code_challenge"], "abc")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:52633/callback")
        XCTAssertEqual(items["state"], "s t")
        XCTAssertNil(items["scope"], "no scope: CloudUp grants what the registered app is allowed")
    }

    func testPasswordSignInsToTheOriginalAPIAreNotBrowserSignIns() throws {
        // Saved before the rebuilt CloudUp (no "api"), and by its password sign-in ("legacy").
        for saved in [#"{"username":"nick","displayName":"Nick","linkToFile":true}"#,
                      #"{"username":"nick","displayName":"Nick","linkToFile":true,"api":"legacy"}"#] {
            let data = Data(saved.utf8)
            let account = try JSONDecoder().decode(CloudUpAccount.self, from: data)
            XCTAssertEqual(account.username, "nick")
            XCTAssertTrue(account.linkToFile)
            XCTAssertFalse(CloudUpAccount.isBrowserSignIn(data), saved)
        }
    }

    func testBrowserSignInsSurviveASaveAndLoad() throws {
        let account = CloudUpAccount(username: "nick", displayName: "Nick", linkToFile: true)
        let data = try JSONEncoder().encode(account)
        XCTAssertTrue(CloudUpAccount.isBrowserSignIn(data))
        XCTAssertEqual(try JSONDecoder().decode(CloudUpAccount.self, from: data), account)
        // Saved by the version that still spoke both APIs.
        let older = Data(#"{"username":"nick","displayName":"Nick","linkToFile":true,"api":"modern"}"#.utf8)
        XCTAssertTrue(CloudUpAccount.isBrowserSignIn(older))
        XCTAssertEqual(try JSONDecoder().decode(CloudUpAccount.self, from: older), account)
    }

    func testTokensAreRenewedAMinuteBeforeTheyExpire() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let token = { (seconds: TimeInterval?) in
            CloudUpTokens(accessToken: "a", refreshToken: "r", expiresAt: seconds.map { now.addingTimeInterval($0) })
        }
        XCTAssertTrue(token(3600).isFresh(at: now))
        XCTAssertFalse(token(30).isFresh(at: now))
        XCTAssertFalse(token(-10).isFresh(at: now))
        XCTAssertTrue(token(nil).isFresh(at: now), "without an expiry the token is used until refused")
    }
}
