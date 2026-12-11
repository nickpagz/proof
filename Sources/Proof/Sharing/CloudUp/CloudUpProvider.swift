import Foundation

/// Non-secret CloudUp settings. The tokens are in the Keychain.
struct CloudUpAccount: Codable, Equatable {
    var username: String
    var displayName: String
    /// Copy the raw image link (cldup.com) instead of the CloudUp page.
    var linkToFile = false

    private static let defaultsKey = "cloudup.account.v1"

    /// `api` is always saved as "modern": accounts saved with "legacy" or without it signed in to
    /// the original API with a password, which `load` discards.
    private enum CodingKeys: String, CodingKey { case username, displayName, linkToFile, api }

    init(username: String, displayName: String, linkToFile: Bool = false) {
        self.username = username
        self.displayName = displayName
        self.linkToFile = linkToFile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        username = try container.decode(String.self, forKey: .username)
        displayName = try container.decode(String.self, forKey: .displayName)
        linkToFile = try container.decodeIfPresent(Bool.self, forKey: .linkToFile) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(username, forKey: .username)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(linkToFile, forKey: .linkToFile)
        try container.encode("modern", forKey: .api)
    }

    /// Whether saved account data came from a browser sign-in. Older data is a password sign-in
    /// to CloudUp's original API, which is retired.
    static func isBrowserSignIn(_ data: Data) -> Bool {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return object?["api"] as? String == "modern"
    }

    /// The saved account. A password sign-in to the original API is forgotten, password included,
    /// so Settings asks for a browser sign-in.
    static func load() -> CloudUpAccount? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let account = try? JSONDecoder().decode(CloudUpAccount.self, from: data) else { return nil }
        guard isBrowserSignIn(data) else {
            Keychain.delete(service: CloudUpProvider.keychainService, account: account.username)
            clear()
            Log.note("forgot the CloudUp password sign-in for \(account.username); CloudUp now signs in through the browser")
            return nil
        }
        return account
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

/// CloudUp, signed in through the browser (OAuth with PKCE, Bearer tokens). Each share is its own
/// stream, so a link never leads to other captures. CloudUp links are unlisted: anyone with the
/// link can open it, nobody can find it otherwise.
///
/// Upload: POST /items without a stream, which makes the item its own stream and answers with a
/// presigned S3 address, PUT the file there, then PATCH the item complete. Delete removes the
/// stream and the item with it.
struct CloudUpProvider: ShareProvider {
    let kind = ProviderKind.cloudup
    static let keychainService = "io.github.nickpagz.proof.cloudup"

    let account: CloudUpAccount?

    init(account: CloudUpAccount? = CloudUpAccount.load()) {
        // `PROOF_CLOUDUP_API` with `PROOF_CLOUDUP_TOKEN` is a test server: a stand-in account,
        // never the one from Settings, and a token that never touches the Keychain.
        if CloudUpTokens.testToken != nil {
            self.account = CloudUpAccount(username: "tester", displayName: "tester")
        } else {
            self.account = account
        }
    }

    var isReady: Bool { account != nil && CloudUpTokens.load() != nil }
    var destinationLabel: String? { account.map { $0.displayName.isEmpty ? $0.username : $0.displayName } }
    /// The upload policy CloudUp hands out caps files at about 200 MB.
    var maxBytes: Int? { 200 * 1024 * 1024 }

    // MARK: Account

    static func signOut() {
        CloudUpTokens.delete()
        CloudUpAccount.clear()
        Log.note("signed out of CloudUp")
    }

    // MARK: Upload

    func upload(_ file: ShareFile, progress: @escaping @Sendable (Double) -> Void) async throws -> ShareResult {
        guard let account else { throw ShareError.notConfigured("Sign in to CloudUp in Settings → Sharing.") }
        try checkSize(file)
        // Without a stream_id CloudUp makes a stream for the item, named after it.
        let item = try await json("POST", "items", body: [
            "filename": file.filename, "mime": file.mimeType, "size": file.byteCount, "title": file.title,
        ])
        guard let streamID = item["stream_id"] as? String else { throw ShareError.unexpected("CloudUp created an item without a stream") }
        do {
            guard let itemID = item["id"] as? String,
                  let s3URL = (item["s3_url"] as? String).flatMap(Self.secure) else {
                throw ShareError.unexpected("CloudUp didn't say where to upload the file")
            }

            // The address is presigned for this object alone. It carries its own authorization,
            // and S3 refuses x-amz-* headers that weren't signed, so only Content-Type goes along.
            Log.note("CloudUp upload to \(s3URL.host ?? "?") for item \(itemID)")
            var put = URLRequest(url: s3URL)
            put.httpMethod = "PUT"
            put.setValue(file.mimeType, forHTTPHeaderField: "Content-Type")
            let (s3Data, s3Response) = try await HTTP.upload(put, file: file.url, progress: progress)
            guard (200..<300).contains(s3Response.statusCode) else {
                throw ShareError.server("CloudUp's storage refused the file: \(HTTP.message(from: s3Data, status: s3Response.statusCode))")
            }

            let done = try await json("PATCH", "items/\(itemID)", body: ["complete": true])
            let pageURL = Self.secure((done["url"] as? String) ?? (item["url"] as? String) ?? "") ?? URL(string: "https://cloudup.com/\(itemID)")!
            let directURL = ((done["direct_url"] as? String) ?? (item["direct_url"] as? String)).flatMap(Self.secure)
            return ShareResult(url: account.linkToFile ? (directURL ?? pageURL) : pageURL, directURL: directURL,
                               receipt: ShareReceipt(kind: .cloudup, identifiers: ["stream": streamID, "item": itemID]))
        } catch {
            // Don't leave an empty stream behind.
            _ = try? await json("DELETE", "streams/\(streamID)", body: nil)
            throw error
        }
    }

    func delete(_ receipt: ShareReceipt) async throws -> ShareDeletionResult {
        guard account != nil else { throw ShareError.notConfigured("Sign in to CloudUp to delete this upload.") }
        // Streams kept their IDs when cloudup.com moved from its original API, so shares made
        // before then are still deletable.
        if let stream = receipt.identifiers["stream"] {
            _ = try await json("DELETE", "streams/\(stream)", body: nil, allowMissing: true)
        } else if let item = receipt.identifiers["item"] {
            _ = try await json("DELETE", "items/\(item)", body: nil, allowMissing: true)
        }
        return .deleted
    }

    // MARK: Plumbing

    /// CloudUp has handed out http:// addresses for its S3 bucket and links. macOS only allows
    /// HTTPS, and S3 and cloudup.com answer the same paths over HTTPS. Local test servers keep
    /// their scheme.
    static func secure(_ string: String) -> URL? {
        guard var components = URLComponents(string: string), components.host != nil else { return nil }
        let local = components.host == "127.0.0.1" || components.host == "localhost"
        if components.scheme == "http" && !local { components.scheme = "https" }
        return components.url
    }

    /// A Bearer-authenticated call. A refused token is renewed once and the call repeated.
    private func json(_ method: String, _ path: String, body: [String: Any]?, allowMissing: Bool = false) async throws -> [String: Any] {
        var tokens = try await CloudUpTokenStore.shared.current()
        var (data, response) = try await send(method, path, body: body, token: tokens.accessToken)
        if response.statusCode == 401 {
            tokens = try await CloudUpTokenStore.shared.replacement(for: tokens.accessToken)
            (data, response) = try await send(method, path, body: body, token: tokens.accessToken)
        }
        switch response.statusCode {
        case 200..<300:
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        case 404 where allowMissing:
            return [:]
        case 401:
            throw CloudUpAuth.expired
        default:
            throw ShareError.server("CloudUp: \(HTTP.message(from: data, status: response.statusCode))")
        }
    }

    private func send(_ method: String, _ path: String, body: [String: Any]?, token: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: CloudUpConfig.apiBase.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await HTTP.send(request)
    }
}
