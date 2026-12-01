import Foundation
import Security

private final class DeveloperRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DeveloperAPI {
    private static let session = URLSession(configuration: .ephemeral, delegate: DeveloperRedirectPolicy(), delegateQueue: nil)

    let server: URL
    let token: String

    init(address: String, token: String) throws {
        server = try Self.serverURL(address)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanToken.hasPrefix("shiphook_"), !cleanToken.contains(where: { $0.isWhitespace }) else {
            throw DeveloperJobError("Enter the developer token created on this server.")
        }
        self.token = cleanToken
    }

    private static func serverURL(_ address: String) throws -> URL {
        guard let url = ShipHookServerAddress.url(address) else {
            throw DeveloperJobError("Use HTTPS for a public server, or HTTP with localhost, a private IP address, or a .local hostname.")
        }
        return url
    }

    static func verifyServer(address: String) async throws -> URL {
        let server = try serverURL(address)
        let url = server.appendingPathComponent("api/v1/developer/setup")
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 15))
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw DeveloperJobError("Update ShipHook on the build Mac to add projects here.")
        }
        try validate(response, data: data)
        guard (try? JSONDecoder().decode(DeveloperServerInfo.self, from: data))?.supportsProjectSetup == true else {
            throw DeveloperJobError("This address did not return a ShipHook project setup response.")
        }
        return server
    }

    struct BrowserSignIn {
        let server: URL
        let challenge: DeveloperSignInChallenge

        var url: URL {
            var components = URLComponents(url: server.appendingPathComponent("developer/connect"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "id", value: challenge.id.uuidString)]
            return components.url!
        }

        func poll() async throws -> String? { try await status().token }

        func status() async throws -> DeveloperSignInResult {
            try await DeveloperAPI.signInRequest("sign-in/poll", server: server, body: JSONEncoder().encode(exchange))
        }

        func cancel() async {
            let _: DeveloperSignInResult? = try? await DeveloperAPI.signInRequest("sign-in/cancel", server: server, body: JSONEncoder().encode(exchange))
        }

        private var exchange: DeveloperSignInExchange {
            DeveloperSignInExchange(id: challenge.id, secret: challenge.secret)
        }
    }

    static func beginBrowserSignIn(address: String, setup: DeveloperProjectSetup? = nil, preferredProjectID: String? = nil) async throws -> BrowserSignIn {
        let server = try serverURL(address)
        let route = setup == nil ? "sign-in/start" : "setup/start"
        let body = try setup.map { try JSONEncoder().encode($0) }
        let query = preferredProjectID.map { [URLQueryItem(name: "project", value: $0)] } ?? []
        let challenge: DeveloperSignInChallenge = try await signInRequest(route, server: server, body: body, query: query)
        return BrowserSignIn(server: server, challenge: challenge)
    }

    private static func signInRequest<T: Decodable>(
        _ route: String, server: URL, body: Data? = nil, query: [URLQueryItem] = []
    ) async throws -> T {
        let endpoint = server.appendingPathComponent("api/v1/developer/\(route)")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        var request = URLRequest(url: components?.url ?? endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 && route.hasSuffix("/start") {
            throw DeveloperJobError("Update ShipHook on the build Mac for guided setup and browser sign-in.")
        }
        try validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func project() async throws -> DeveloperProject { try await json("project") }
    func serverStatus() async throws -> DeveloperProjectServerStatus { try await json("status") }
    func releases() async throws -> [DeveloperReleaseBuild] { try await json("releases") }
    func buildLog() async throws -> DeveloperReleaseLog { try await json("build-log") }
    func releaseSource() async throws -> DeveloperReleaseSource {
        let source: DeveloperReleaseSource = try await json("release-source")
        guard !source.branch.isEmpty, source.commit.utf8.count == 40,
              source.commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw DeveloperJobError("The build Mac returned an invalid release commit.")
        }
        return source
    }
    func checkServer() async throws {
        let _: DeveloperProjectServerStatus = try await json(post("check"))
    }
    func jobs() async throws -> [DeveloperJob] { try await json("jobs") }

    func submit(_ input: DeveloperJobRequest) async throws -> DeveloperJob {
        try await json(post("jobs", body: try JSONEncoder().encode(input), contentType: "application/json"))
    }

    func runWorkingCopy(_ snapshot: DeveloperWorkingCopyBuild) async throws -> DeveloperJob {
        try await json(post("run", body: try JSONEncoder().encode(snapshot), contentType: "application/json"))
    }

    func stopWorkingCopy(_ id: UUID) async throws -> DeveloperJob {
        try await json(post("run/stop", id: id))
    }

    func log(for job: DeveloperJob) async throws -> String {
        let (data, response) = try await Self.session.data(for: makeRequest("log", id: job.id))
        try Self.validate(response, data: data)
        return String(decoding: data, as: UTF8.self)
    }

    func importArchive(_ archive: URL, onProgress: @escaping @MainActor (Double) -> Void) async throws -> DeveloperJob {
        guard archive.isFileURL, archive.pathExtension == "xcarchive",
              FileManager.default.fileExists(atPath: archive.appendingPathComponent("Info.plist").path) else {
            throw DeveloperJobError("Choose a valid .xcarchive from Xcode.")
        }
        let packed = FileManager.default.temporaryDirectory.appendingPathComponent("shiphook-\(UUID().uuidString).tar")
        defer { try? FileManager.default.removeItem(at: packed) }
        try await Task.detached(priority: .userInitiated) {
            _ = try ProcessCommandRunner().run("/usr/bin/tar", arguments: [
                "--format", "pax", "--no-mac-metadata", "-cf", packed.path, "-C", archive.path, "."
            ], currentDirectory: archive.path)
        }.value
        let size = try packed.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= DeveloperArchiveUpload.maximumSize else {
            throw DeveloperJobError("The archive is larger than 512 MiB.")
        }
        let input = DeveloperArchiveUpload(name: archive.lastPathComponent, size: size)
        let id: UUID = try await json(post("archive", body: try JSONEncoder().encode(input), contentType: "application/json"))
        do {
            let handle = try FileHandle(forReadingFrom: packed)
            defer { try? handle.close() }
            var offset = 0
            while offset < size {
                try Task.checkCancellation()
                guard let data = try handle.read(upToCount: DeveloperArchiveUpload.chunkSize), !data.isEmpty else {
                    throw DeveloperJobError("The archive could not be read.")
                }
                let accepted: Int = try await json(post("archive/chunk", id: id, offset: offset, body: data))
                guard accepted == offset + data.count else { throw DeveloperJobError("The upload did not advance as expected.") }
                offset = accepted
                await onProgress(Double(offset) / Double(size))
            }
            return try await json(post("archive/finish", id: id))
        } catch {
            let _: Bool? = try? await json(post("archive/cancel", id: id))
            throw error
        }
    }

    func download(_ job: DeveloperJob, to destination: URL, replaceExisting: Bool = true) async throws {
        let (temporaryFile, response) = try await Self.session.download(for: makeRequest("download", id: job.id))
        try Self.validate(response)
        guard (response as? HTTPURLResponse)?.mimeType == "application/zip" else {
            throw DeveloperJobError("The server did not return a build archive.")
        }

        let fileManager = FileManager.default
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".shiphook-\(UUID().uuidString).zip")
        defer { try? fileManager.removeItem(at: staged) }
        try fileManager.copyItem(at: temporaryFile, to: staged)
        if replaceExisting && fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fileManager.moveItem(at: staged, to: destination)
        }
    }

    private func makeRequest(_ route: String, id: UUID? = nil, offset: Int? = nil) -> URLRequest {
        var components = URLComponents(url: server.appendingPathComponent("api/v1/developer/\(route)"), resolvingAgainstBaseURL: false)!
        if let id {
            var items = [URLQueryItem(name: "id", value: id.uuidString)]
            if let offset { items.append(URLQueryItem(name: "offset", value: String(offset))) }
            components.queryItems = items
        }
        var request = URLRequest(url: components.url!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func post(_ route: String, id: UUID? = nil, offset: Int? = nil, body: Data? = nil, contentType: String = "application/octet-stream") -> URLRequest {
        var request = makeRequest(route, id: id, offset: offset)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        return request
    }

    private func json<T: Decodable>(_ route: String) async throws -> T { try await json(makeRequest(route)) }

    private func json<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await Self.session.data(for: request)
        try Self.validate(response, data: data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw DeveloperJobError("The server returned an unexpected response. Check the server URL and ShipHook version.")
        }
    }

    private static func validate(_ response: URLResponse, data: Data? = nil) throws {
        guard let response = response as? HTTPURLResponse else {
            throw DeveloperJobError("The server returned an invalid response.")
        }
        guard !(200..<300).contains(response.statusCode) else { return }
        struct Failure: Decodable { var error: String }
        if let data, let error = try? JSONDecoder().decode(Failure.self, from: data) {
            throw DeveloperJobError(error.error)
        }
        if response.statusCode == 401 {
            throw DeveloperJobError("Your ShipHook connection has expired or lacks permission for this action.")
        }
        throw DeveloperJobError("ShipHook returned HTTP \(response.statusCode).")
    }
}

enum DeveloperCredentials {
    private static let service = "com.example.ShipHookDeveloper.server"

    private static func query(server: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: server]
    }

    static func load(server: String) -> String? {
        var query = query(server: server)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ token: String, server: String) throws {
        let query = query(server: server)
        let value = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DeveloperJobError("Could not save the developer token in Keychain (\(status)).") }
    }

    @discardableResult
    static func forget(server: String) -> OSStatus {
        SecItemDelete(query(server: server) as CFDictionary)
    }
}

struct DeveloperGitHubProfile: Codable, Equatable, Identifiable {
    let id: Int
    let login: String
    let name: String?
    private let pictureURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, login, name
        case pictureURL = "avatar_url"
    }

    var avatarURL: URL? {
        guard let pictureURL, pictureURL.scheme == "https", pictureURL.host == "avatars.githubusercontent.com" else { return nil }
        return pictureURL
    }

    var displayName: String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return login }
        return name
    }
}

enum DeveloperGitHubCredentials {
    static let revisionKey = "DeveloperGitHubCredentialRevision"
    private static let accountsKey = "DeveloperGitHubAccounts"
    private static let legacyAccount = "github.com:personal-access-token"

    enum Selection: Codable, Equatable {
        case legacy, system, account(Int)
    }

    struct Accounts: Codable, Equatable {
        var profiles: [DeveloperGitHubProfile] = []
        var selection: Selection = .legacy

        var activeProfile: DeveloperGitHubProfile? {
            guard case let .account(id) = selection else { return nil }
            return profiles.first { $0.id == id }
        }
    }

    static func accounts() -> Accounts {
        guard let data = UserDefaults.standard.data(forKey: accountsKey),
              let accounts = try? JSONDecoder().decode(Accounts.self, from: data) else { return Accounts() }
        return accounts
    }

    static func load() throws -> String? {
        switch accounts().selection {
        case .legacy: return legacyToken()
        case .system: return nil
        case let .account(id):
            guard let token = DeveloperCredentials.load(server: key(for: id)) else {
                throw DeveloperJobError("This account’s GitHub token is unavailable. Add the account again or switch to another account.")
            }
            return token
        }
    }

    static func legacyToken() -> String? { DeveloperCredentials.load(server: legacyAccount) }

    static func validatedToken(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(allowed.contains) else {
            throw DeveloperJobError("Enter a GitHub personal access token.")
        }
        return trimmed
    }

    static func profile(for token: String) async throws -> DeveloperGitHubProfile {
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw DeveloperJobError("GitHub returned an invalid response.")
        }
        switch response.statusCode {
        case 200: return try JSONDecoder().decode(DeveloperGitHubProfile.self, from: data)
        case 401: throw DeveloperJobError("GitHub rejected this token. Check whether it expired or was revoked.")
        case 429:
            fallthrough
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
            || response.value(forHTTPHeaderField: "Retry-After") != nil:
            throw DeveloperJobError("GitHub is rate-limiting requests. Try again later.")
        default: throw DeveloperJobError("GitHub returned HTTP \(response.statusCode) while checking the account.")
        }
    }

    static func save(_ token: String, for profile: DeveloperGitHubProfile, in accounts: Accounts) throws -> Accounts {
        var updated = accounts
        updated.profiles.removeAll { $0.id == profile.id }
        updated.profiles.append(profile)
        updated.profiles.sort { $0.login.localizedCaseInsensitiveCompare($1.login) == .orderedAscending }
        updated.selection = .account(profile.id)
        try DeveloperCredentials.save(token, server: key(for: profile.id))
        try persist(updated)
        if legacyToken() == token { DeveloperCredentials.forget(server: legacyAccount) }
        return updated
    }

    static func select(_ selection: Selection, in accounts: Accounts) throws -> Accounts {
        if case let .account(id) = selection, DeveloperCredentials.load(server: key(for: id)) == nil {
            throw DeveloperJobError("This account’s token is missing from Keychain. Add the account again with a new token.")
        }
        var updated = accounts
        updated.selection = selection
        try persist(updated)
        return updated
    }

    static func forget(_ profile: DeveloperGitHubProfile, in accounts: Accounts) throws -> Accounts {
        try removeToken(key(for: profile.id))
        var updated = accounts
        updated.profiles.removeAll { $0.id == profile.id }
        if updated.selection == .account(profile.id) { updated.selection = .system }
        try persist(updated)
        return updated
    }

    static func forgetLegacy(in accounts: Accounts) throws -> Accounts {
        try removeToken(legacyAccount)
        return accounts.selection == .legacy ? try select(.system, in: accounts) : accounts
    }

    private static func removeToken(_ account: String) throws {
        let status = DeveloperCredentials.forget(server: account)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeveloperJobError("Could not remove the GitHub token from Keychain (\(status)).")
        }
    }

    private static func persist(_ accounts: Accounts) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(accounts), forKey: accountsKey)
        UserDefaults.standard.set(UUID().uuidString, forKey: revisionKey)
    }

    private static func key(for id: Int) -> String { "github.com:personal-access-token:\(id)" }
}
