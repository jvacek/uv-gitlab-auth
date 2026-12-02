import Foundation

public struct TokenInfo: Sendable, Equatable {
    public let name: String
    public let scopes: Set<String>
    public let expiresAt: Date?

    public init(name: String, scopes: Set<String>, expiresAt: Date?) {
        self.name = name
        self.scopes = scopes
        self.expiresAt = expiresAt
    }

    public var missingScopes: [String] {
        var missing: [String] = []
        if scopes.isDisjoint(with: ["read_api", "api"]) { missing.append("read_api") }
        if scopes.isDisjoint(with: ["self_rotate", "api"]) { missing.append("self_rotate") }
        return missing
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

public struct RotatedToken: Sendable {
    public let token: String
    public let expiresAt: Date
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
    func rotate(_ token: String, expiresAt: Date) async throws -> RotatedToken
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

    /// GitLab's new token form with the name, description and scopes filled in.
    public func newTokenURL(description: String) -> URL {
        var url = URLComponents(string: "\(server)/-/user_settings/personal_access_tokens")!
        url.queryItems = [
            URLQueryItem(name: "name", value: "uv-gitlab-auth"),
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
        return TokenInfo(
            name: body["name"] as? String ?? "",
            scopes: Set(body["scopes"] as? [String] ?? []),
            expiresAt: (body["expires_at"] as? String).flatMap(Day.parse)
        )
    }

    /// Swaps the token for a new one. GitLab revokes the old token immediately.
    public func rotate(_ token: String, expiresAt: Date) async throws -> RotatedToken {
        let body = try await request(
            "POST", "personal_access_tokens/self/rotate", token: token,
            form: "expires_at=\(Day.format(expiresAt))"
        ) as? [String: Any] ?? [:]
        // The old token is already revoked, so keep the new one even if the rest looks off.
        guard let new = body["token"] as? String else {
            throw GitLabError.http(status: 200, body: "unexpected rotate response")
        }
        return RotatedToken(token: new, expiresAt: (body["expires_at"] as? String).flatMap(Day.parse) ?? expiresAt)
    }

    /// Keeps nothing on disk, and follows no redirects: the token header would go along to
    /// wherever they lead.
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    private func request(
        _ method: String, _ path: String, token: String, form: String? = nil
    ) async throws -> Any {
        var request = URLRequest(url: URL(string: "\(api.absoluteString)/\(path)")!, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.utf8)
        }
        let (data, response) = try await Self.session.data(for: request)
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
        return try JSONSerialization.jsonObject(with: data)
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
