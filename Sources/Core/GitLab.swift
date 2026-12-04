import Foundation

public struct TokenInfo: Sendable, Equatable {
    /// `granular` alone for a fine-grained token, whose rights are in `permissions` instead.
    public let scopes: Set<String>
    /// What a fine-grained token may do. GitLab lists it from 19.5 on; nil before that.
    public let permissions: Set<String>?
    public let expiresAt: Date?
    public let id: Int?

    public init(scopes: Set<String>, permissions: Set<String>? = nil, expiresAt: Date?, id: Int? = nil) {
        self.id = id
        self.scopes = scopes
        self.permissions = permissions
        self.expiresAt = expiresAt
    }

    /// What a fine-grained token needs: finding the registries in the user's groups, reading them,
    /// and renewing itself. Without a revoke or create permission, a leaked token can't make others.
    static let groupPermissions = ["read_package", "read_group"]
    static let userPermissions = ["read_group", "read_personal_access_token", "rotate_personal_access_token"]

    public var missingScopes: [String] {
        if scopes.contains("granular") {
            guard let permissions else { return [] }  // an older GitLab doesn't say, so trust it
            return ["read_package", "read_group", "read_personal_access_token", "rotate_personal_access_token"]
                .filter { !permissions.contains($0) }
        }
        var missing: [String] = []
        if scopes.isDisjoint(with: ["read_api", "api"]) { missing.append("read_api") }
        if scopes.isDisjoint(with: ["self_rotate", "api"]) { missing.append("self_rotate") }
        return missing
    }

    /// Scopes of a legacy token beyond what uv and renewal need. Renewal keeps such a token alive
    /// for good, so everything it can do stays open to whoever gets hold of it.
    public var extraScopes: [String] {
        if scopes.contains("granular") { return [] }
        return scopes.subtracting(["read_api", "self_rotate"]).sorted()
    }
}

/// A group's PyPI registry, which also serves the packages of its subgroups.
public struct Registry: Hashable, Sendable {
    public let group: String
    public let indexURL: URL

    public init(group: String, indexURL: URL) {
        self.group = group
        self.indexURL = indexURL
    }
}

/// A token GitLab just created or rotated.
public struct NewToken: Sendable {
    public let token: String
    public let expiresAt: Date
    /// What `revokeToken(id:with:)` takes.
    public let id: Int?

    public init(token: String, expiresAt: Date, id: Int? = nil) {
        self.token = token
        self.expiresAt = expiresAt
        self.id = id
    }
}

public enum GitLabError: Error, LocalizedError {
    case notARegistryURL(String)
    case notHTTPS(String)
    case tokenRejected
    case http(status: Int, body: String)

    public var errorDescription: String? {
        switch self {
        case .notARegistryURL(let url):
            "\(url) is not a GitLab package registry URL: there's no /api/v4/ in it."
        case .notHTTPS(let url):
            "\(url) doesn't use https, so the token would travel unencrypted."
        case .tokenRejected:
            "GitLab rejected the token. It was revoked, expired or renewed on another machine."
        case .http(let status, let body):
            "GitLab answered with HTTP \(status): \(body)"
        }
    }
}

/// The token endpoints of the GitLab instance that serves a package registry.
public protocol TokenAPI: Sendable {
    func tokenInfo(_ token: String) async throws -> TokenInfo
    func rotate(_ token: String, expiresAt: Date) async throws -> NewToken
}

public struct GitLab: TokenAPI {
    public let api: URL

    public init(server: URL) throws {
        guard server.scheme == "https" else { throw GitLabError.notHTTPS(server.withoutUserInfo.absoluteString) }
        api = server.withoutUserInfo.appending(path: "api/v4")
    }

    public init(indexURL: URL) throws {
        let index = indexURL.withoutUserInfo
        guard index.scheme == "https" else { throw GitLabError.notHTTPS(index.absoluteString) }
        guard let range = index.absoluteString.range(of: "/api/v4/") else {
            throw GitLabError.notARegistryURL(index.absoluteString)
        }
        api = URL(string: String(index.absoluteString[..<range.lowerBound]) + "/api/v4")!
    }

    /// The address people open in a browser, with any port and path the instance lives under.
    public var server: String {
        String(api.absoluteString.dropLast("/api/v4".count))
    }

    static let tokenName = "uv-gitlab-auth"

    /// GitLab's new token form with the name, description and scopes filled in.
    public func newTokenURL(description: String) -> URL {
        var url = URLComponents(string: "\(server)/-/user_settings/personal_access_tokens")!
        url.queryItems = [
            URLQueryItem(name: "name", value: Self.tokenName),
            URLQueryItem(name: "description", value: description),
            URLQueryItem(name: "scopes", value: "read_api,self_rotate"),
        ]
        return url.url!
    }

    /// The topmost groups the token can see that have Python packages.
    public func registries(_ token: String) async throws -> [Registry] {
        let groups = try await request("GET", "groups?min_access_level=10&per_page=100", token: token) as? [[String: Any]] ?? []
        let sorted = groups
            .compactMap { g in (g["id"] as? Int).flatMap { id in (g["full_path"] as? String).map { (id, $0) } } }
            .sorted { $0.1 < $1.1 }

        var found: [Registry] = []
        for (id, path) in sorted where !found.contains(where: { path.hasPrefix($0.group + "/") }) {
            let packages = try await request("GET", "groups/\(id)/packages?package_type=pypi&per_page=1", token: token) as? [Any] ?? []
            if !packages.isEmpty {
                found.append(Registry(group: path, indexURL: api.appending(path: "groups/\(id)/-/packages/pypi/simple")))
            }
        }
        return found
    }

    public func tokenInfo(_ token: String) async throws -> TokenInfo {
        let body = try await request("GET", "personal_access_tokens/self", token: token) as? [String: Any] ?? [:]
        let granular = body["granular_scopes"] as? [[String: Any]]
        return TokenInfo(
            scopes: Set(body["scopes"] as? [String] ?? []),
            permissions: granular.map { Set($0.flatMap { $0["permissions"] as? [String] ?? [] }) },
            expiresAt: (body["expires_at"] as? String).flatMap(Day.parse),
            id: body["id"] as? Int
        )
    }

    /// Revokes the access token with this id, using `token`, which may be an OAuth token.
    public func revokeToken(id: Int, with token: String) async throws {
        _ = try await request("DELETE", "personal_access_tokens/\(id)", token: token)
    }

    /// The username of whoever the token belongs to.
    public func username(_ token: String) async throws -> String {
        let body = try await request("GET", "user", token: token) as? [String: Any] ?? [:]
        return body["username"] as? String ?? ""
    }

    /// Creates a fine-grained token with what uv and renewal need. `token` is the OAuth token from
    /// signing in: GitLab only lets a legacy token create tokens that can't do anything useful here.
    public func createToken(_ token: String, description: String, expiresAt: Date) async throws -> NewToken {
        let fields: [String: Any] = [
            "name": Self.tokenName,
            "description": description,
            "expires_at": Day.format(expiresAt),
            "granular_scopes": [
                ["access": "all_memberships", "permissions": TokenInfo.groupPermissions],
                ["access": "user", "permissions": TokenInfo.userPermissions],
            ],
        ]
        let body = try await request(
            "POST", "user/personal_access_tokens", token: token,
            body: .json(try JSONSerialization.data(withJSONObject: fields))
        ) as? [String: Any] ?? [:]
        guard let new = body["token"] as? String else {
            throw GitLabError.http(status: 200, body: "unexpected response when creating the token")
        }
        return NewToken(token: new, expiresAt: (body["expires_at"] as? String).flatMap(Day.parse) ?? expiresAt,
                        id: body["id"] as? Int)
    }

    /// Swaps the token for a new one. GitLab revokes the old token immediately.
    public func rotate(_ token: String, expiresAt: Date) async throws -> NewToken {
        let body = try await request(
            "POST", "personal_access_tokens/self/rotate", token: token,
            body: .form("expires_at=\(Day.format(expiresAt))")
        ) as? [String: Any] ?? [:]
        // The old token is already revoked, so keep the new one even if the rest looks off.
        guard let new = body["token"] as? String else {
            throw GitLabError.http(status: 200, body: "unexpected rotate response")
        }
        return NewToken(token: new, expiresAt: (body["expires_at"] as? String).flatMap(Day.parse) ?? expiresAt)
    }

    /// Keeps nothing on disk, and follows no redirects: the token would go along to wherever they lead.
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    enum Body {
        case form(String)
        case json(Data)
    }

    private func request(
        _ method: String, _ path: String, token: String, body: Body? = nil
    ) async throws -> Any {
        var request = URLRequest(url: URL(string: "\(api.absoluteString)/\(path)")!, timeoutInterval: 30)
        request.httpMethod = method
        // GitLab takes personal access tokens and OAuth tokens alike this way.
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await Self.send(request, body: body)
    }

    /// Sends the request and returns the JSON GitLab answered with, or throws on any other answer.
    static func send(_ request: URLRequest, body: Body?) async throws -> Any {
        var request = request
        switch body {
        case .form(let form):
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.utf8)
        case .json(let data):
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        case nil:
            break
        }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 401 { throw GitLabError.tokenRejected }
        if (300..<400).contains(status) {
            let location = http?.value(forHTTPHeaderField: "Location") ?? "another address"
            throw GitLabError.http(status: status, body: "redirected to \(location). Use that address instead.")
        }
        guard (200..<300).contains(status) else {
            // Error pages can be whole HTML documents; this ends up in the window and the log.
            let body = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitLabError.http(status: status, body: body)
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)  // DELETE answers 204
    }
}

/// GitLab dates are calendar days, which this keeps as midnight UTC.
public enum Day {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    public static func parse(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func format(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func today(_ now: Date = Date()) -> Date {
        calendar.startOfDay(for: now)
    }

    public static func adding(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date)!
    }

    public static func between(_ start: Date, _ end: Date) -> Int {
        calendar.dateComponents([.day], from: start, to: end).day!
    }
}

extension URL {
    public var withoutUserInfo: URL {
        guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        parts.user = nil
        parts.password = nil
        return parts.url ?? self
    }
}
