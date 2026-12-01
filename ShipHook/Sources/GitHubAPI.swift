import Foundation

enum GitHubAPIError: LocalizedError {
    case invalidResponse
    case unexpectedStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "GitHub returned an invalid response."
        case let .unexpectedStatus(code, message):
            return "GitHub returned HTTP \(code): \(message)"
        }
    }
}

struct GitHubReleaseSummary: Identifiable, Equatable, Hashable {
    struct Author: Equatable, Hashable {
        var login: String
        var avatarURL: URL?
        var profileURL: URL?
    }

    var id: Int
    var tagName: String
    var name: String
    var body: String
    var isPrerelease: Bool
    var publishedAt: Date?
    var htmlURL: URL?
    var author: Author?
    var versionTagPrefix = "v"

    var isBeta: Bool {
        isPrerelease || tagName.lowercased().hasSuffix("-beta")
    }

    var versionLabel: String {
        var version = tagName
        if version.hasPrefix(versionTagPrefix) {
            version.removeFirst(versionTagPrefix.count)
        }
        if version.lowercased().hasSuffix("-beta") {
            version = String(version.dropLast("-beta".count))
        }
        return version
    }
}

struct GitHubCommitAuthor: Equatable, Hashable {
    var displayName: String
    var login: String?
    var avatarURL: URL?
    var profileURL: URL?
}

struct GitHubAuthenticatedUser: Codable, Equatable, Hashable {
    var login: String
    var name: String?
    var avatarURL: URL?
    var profileURL: URL?
}

struct GitHubRepositorySummary: Codable, Equatable, Hashable, Identifiable {
    var id: Int
    var name: String
    var fullName: String
    var ownerLogin: String
    var defaultBranch: String
    var htmlURL: URL?
    var cloneURL: URL?
    var sshURL: String?
    var isPrivate: Bool
    var isFork: Bool
    var pushedAt: Date?
}

struct GitHubAPI {
    private let session: URLSession = .shared

    func authenticatedUser(token: String?) async throws -> GitHubAuthenticatedUser {
        let url = URL(string: "https://api.github.com/user")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "GET"

        let (data, response) = try await session.data(for: request)
        try validateResponse(data: data, response: response)
        let payload = try JSONDecoder.github.decode(UserResponse.self, from: data)
        return GitHubAuthenticatedUser(
            login: payload.login,
            name: payload.name,
            avatarURL: URL(string: payload.avatarURL),
            profileURL: URL(string: payload.htmlURL)
        )
    }

    func listAuthenticatedRepositories(token: String?, perPage: Int = 100) async throws -> [GitHubRepositorySummary] {
        let url = URL(string: "https://api.github.com/user/repos?per_page=\(max(1, min(perPage, 100)))&sort=pushed&affiliation=owner,collaborator,organization_member")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "GET"

        let (data, response) = try await session.data(for: request)
        try validateResponse(data: data, response: response)
        let payload = try JSONDecoder.github.decode([RepositoryResponse].self, from: data)
        return payload.map { repository in
            GitHubRepositorySummary(
                id: repository.id,
                name: repository.name,
                fullName: repository.fullName,
                ownerLogin: repository.owner.login,
                defaultBranch: repository.defaultBranch,
                htmlURL: URL(string: repository.htmlURL),
                cloneURL: URL(string: repository.cloneURL),
                sshURL: repository.sshURL,
                isPrivate: repository.private,
                isFork: repository.fork,
                pushedAt: repository.pushedAt
            )
        }
    }

    func latestBranchSnapshot(
        owner: String,
        repo: String,
        branch: String,
        token: String?
    ) async throws -> GitHubBranchSnapshot {
        let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?
            .replacingOccurrences(of: "/", with: "%2F")
        guard let encodedBranch else {
            throw GitHubAPIError.invalidResponse
        }

        let base = "https://api.github.com/repos/\(owner)/\(repo)"
        let url = URL(string: "\(base)/branches/\(encodedBranch)")!
        let (data, response) = try await session.data(for: makeRequest(url: url, token: token))
        try validateResponse(data: data, response: response)
        let decoder = JSONDecoder.github
        var commit = try decoder.decode(BranchResponse.self, from: data).commit
        while ShipHookFeedCommit.isManaged(commit.commit.message), let parent = commit.parents?.first {
            guard let url = URL(string: "\(base)/commits/\(parent.sha)") else { throw GitHubAPIError.invalidResponse }
            let (data, response) = try await session.data(for: makeRequest(url: url, token: token))
            try validateResponse(data: data, response: response)
            commit = try decoder.decode(BranchResponse.CommitNode.self, from: data)
        }
        return GitHubBranchSnapshot(
            sha: commit.sha,
            committedAt: commit.commit.author.date,
            message: commit.commit.message,
            htmlURL: URL(string: commit.htmlURL),
            authorLogin: commit.author?.login,
            authorAvatarURL: URL(string: commit.author?.avatarURL ?? ""),
            authorProfileURL: URL(string: commit.author?.htmlURL ?? "")
        )
    }

    func listReleases(
        owner: String,
        repo: String,
        token: String?,
        perPage: Int = 20,
        tagPrefix: String? = nil
    ) async throws -> [GitHubReleaseSummary] {
        let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? owner
        let encodedRepo = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let url = URL(string: "https://api.github.com/repos/\(encodedOwner)/\(encodedRepo)/releases?per_page=\(tagPrefix == nil ? max(1, min(perPage, 100)) : 100)")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "GET"

        let (data, response) = try await session.data(for: request)
        try validateResponse(data: data, response: response)
        let payload = try JSONDecoder.github.decode([ReleaseResponse].self, from: data)
        return payload.compactMap { release in
            if let tagPrefix {
                guard ShipHookReleaseTag.matches(release.tagName, prefix: tagPrefix) else { return nil }
            }
            return GitHubReleaseSummary(
                id: release.id,
                tagName: release.tagName,
                name: release.name ?? release.tagName,
                body: release.body ?? "",
                isPrerelease: release.prerelease,
                publishedAt: release.publishedAt,
                htmlURL: URL(string: release.htmlURL),
                author: release.author.map {
                    GitHubReleaseSummary.Author(
                        login: $0.login,
                        avatarURL: URL(string: $0.avatarURL),
                        profileURL: URL(string: $0.htmlURL)
                    )
                },
                versionTagPrefix: tagPrefix ?? "v"
            )
        }.prefix(max(1, perPage)).map { $0 }
    }

    func commitAuthor(
        owner: String,
        repo: String,
        sha: String,
        token: String?
    ) async throws -> GitHubCommitAuthor? {
        let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? owner
        let encodedRepo = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let encodedSHA = sha.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sha
        let url = URL(string: "https://api.github.com/repos/\(encodedOwner)/\(encodedRepo)/commits/\(encodedSHA)")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "GET"

        let (data, response) = try await session.data(for: request)
        try validateResponse(data: data, response: response)
        let payload = try JSONDecoder.github.decode(CommitResponse.self, from: data)

        if let author = payload.author {
            return GitHubCommitAuthor(
                displayName: "@\(author.login)",
                login: author.login,
                avatarURL: URL(string: author.avatarURL),
                profileURL: URL(string: author.htmlURL)
            )
        }

        if let commitAuthor = payload.commit.author {
            let email = commitAuthor.email.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = commitAuthor.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && !email.isEmpty {
                return GitHubCommitAuthor(displayName: "\(name) <\(email)>", login: nil, avatarURL: nil, profileURL: nil)
            }
            if !name.isEmpty {
                return GitHubCommitAuthor(displayName: name, login: nil, avatarURL: nil, profileURL: nil)
            }
        }

        return nil
    }

    func deleteRelease(
        owner: String,
        repo: String,
        releaseID: Int,
        token: String?
    ) async throws {
        let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? owner
        let encodedRepo = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let url = URL(string: "https://api.github.com/repos/\(encodedOwner)/\(encodedRepo)/releases/\(releaseID)")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "DELETE"

        let (data, response) = try await session.data(for: request)
        try validateResponse(data: data, response: response, acceptedCodes: [204])
    }

    func deleteTagReference(
        owner: String,
        repo: String,
        tagName: String,
        token: String?
    ) async throws {
        let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? owner
        let encodedRepo = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let encodedTag = tagName
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?
            .replacingOccurrences(of: "/", with: "%2F") ?? tagName
        let url = URL(string: "https://api.github.com/repos/\(encodedOwner)/\(encodedRepo)/git/refs/tags/\(encodedTag)")!
        var request = makeRequest(url: url, token: token)
        request.httpMethod = "DELETE"

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.invalidResponse
        }
        if http.statusCode == 404 {
            return
        }
        try validateResponse(data: data, response: response, acceptedCodes: [204])
    }

    private func makeRequest(url: URL, token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ShipHook", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func validateResponse(
        data: Data,
        response: URLResponse,
        acceptedCodes: Set<Int> = Set(200..<300)
    ) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.invalidResponse
        }

        guard acceptedCodes.contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw GitHubAPIError.unexpectedStatus(http.statusCode, message)
        }
    }
}

private extension JSONDecoder {
    static var github: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private struct BranchResponse: Decodable {
    struct CommitNode: Decodable {
        struct User: Decodable {
            var login: String
            var avatarURL: String
            var htmlURL: String

            enum CodingKeys: String, CodingKey {
                case login
                case avatarURL = "avatar_url"
                case htmlURL = "html_url"
            }
        }

        struct CommitDetails: Decodable {
            struct Author: Decodable {
                var date: Date
            }

            var message: String
            var author: Author
        }

        var sha: String
        var htmlURL: String
        var commit: CommitDetails
        var author: User?
        var parents: [Parent]?

        struct Parent: Decodable {
            var sha: String
        }

        enum CodingKeys: String, CodingKey {
            case sha
            case htmlURL = "html_url"
            case commit
            case author
            case parents
        }
    }

    var commit: CommitNode
}

private struct ReleaseResponse: Decodable {
    struct Author: Decodable {
        var login: String
        var avatarURL: String
        var htmlURL: String

        enum CodingKeys: String, CodingKey {
            case login
            case avatarURL = "avatar_url"
            case htmlURL = "html_url"
        }
    }

    var id: Int
    var tagName: String
    var name: String?
    var body: String?
    var prerelease: Bool
    var publishedAt: Date?
    var htmlURL: String
    var author: Author?

    enum CodingKeys: String, CodingKey {
        case id
        case tagName = "tag_name"
        case name
        case body
        case prerelease
        case publishedAt = "published_at"
        case htmlURL = "html_url"
        case author
    }
}

private struct CommitResponse: Decodable {
    struct Author: Decodable {
        var login: String
        var avatarURL: String
        var htmlURL: String

        enum CodingKeys: String, CodingKey {
            case login
            case avatarURL = "avatar_url"
            case htmlURL = "html_url"
        }
    }

    struct CommitDetails: Decodable {
        struct CommitAuthor: Decodable {
            var name: String
            var email: String
        }

        var author: CommitAuthor?
    }

    var author: Author?
    var commit: CommitDetails
}

private struct UserResponse: Decodable {
    var login: String
    var name: String?
    var avatarURL: String
    var htmlURL: String

    enum CodingKeys: String, CodingKey {
        case login
        case name
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
    }
}

private struct RepositoryResponse: Decodable {
    struct Owner: Decodable {
        var login: String
    }

    var id: Int
    var name: String
    var fullName: String
    var owner: Owner
    var defaultBranch: String
    var htmlURL: String
    var cloneURL: String
    var sshURL: String
    var `private`: Bool
    var fork: Bool
    var pushedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case fullName = "full_name"
        case owner
        case defaultBranch = "default_branch"
        case htmlURL = "html_url"
        case cloneURL = "clone_url"
        case sshURL = "ssh_url"
        case `private` = "private"
        case fork
        case pushedAt = "pushed_at"
    }
}

enum GitHubGitAuthentication {
    static func environment(owner: String, repository: String, token: String?) -> [String: String] {
        guard let token, !token.isEmpty, !owner.isEmpty, !repository.isEmpty else {
            return ["GIT_TERMINAL_PROMPT": "0"]
        }
        let scope = "http.https://github.com/\(owner)/\(repository)"
        let password = Data("x-access-token:\(token)".utf8).base64EncodedString()
        return [
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_COUNT": "4",
            "GIT_CONFIG_KEY_0": scope + ".git.extraHeader",
            "GIT_CONFIG_VALUE_0": "Authorization: Basic \(password)",
            "GIT_CONFIG_KEY_1": scope + ".git.followRedirects",
            "GIT_CONFIG_VALUE_1": "false",
            "GIT_CONFIG_KEY_2": scope + ".extraHeader",
            "GIT_CONFIG_VALUE_2": "Authorization: Basic \(password)",
            "GIT_CONFIG_KEY_3": scope + ".followRedirects",
            "GIT_CONFIG_VALUE_3": "false"
        ]
    }
}
