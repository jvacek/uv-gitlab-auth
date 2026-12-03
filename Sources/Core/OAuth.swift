import CryptoKit
import Foundation

/// An OAuth application registered on a GitLab instance. The app signs in with it only to create
/// the token uv gets, then revokes the OAuth token.
public struct OAuthApp: Sendable {
    /// Registered on gitlab.com as a non-confidential app with the `api` scope and `redirectURI`.
    public static let gitLabCom = OAuthApp(server: URL(string: "https://gitlab.com")!, clientID: "513899f368d6d7d08cefc3c55dc7c836ee26b4f693766403bc4e61c8d625645d")

    public static let callbackScheme = "uv-gitlab-auth"
    static let redirectURI = "\(callbackScheme)://oauth/callback"

    public let server: URL
    public let clientID: String

    public init(server: URL, clientID: String) {
        self.server = server
        self.clientID = clientID
    }

    /// Ends the OAuth token's access right away instead of after its two hours.
    public func revoke(_ token: String) async throws {
        _ = try await post("oauth/revoke", ["client_id": clientID, "token": token])
    }

    func post(_ path: String, _ fields: [String: String]) async throws -> Any {
        var request = URLRequest(url: server.appending(path: path), timeoutInterval: 30)
        request.httpMethod = "POST"
        var form = URLComponents()
        form.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves + alone, which a form body reads as a space.
        let body = form.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B")
        return try await GitLab.send(request, body: .form(body))
    }
}

/// One browser sign-in, with PKCE in place of the client secret a desktop app can't keep.
public struct SignIn: Sendable {
    public let app: OAuthApp
    /// Only this app knows it, so a code caught on the way back is useless to anyone else.
    let verifier: String
    /// Ties the answer to this sign-in.
    let state: String

    public init(app: OAuthApp) {
        self.init(app: app, verifier: Self.random(), state: Self.random())
    }

    init(app: OAuthApp, verifier: String, state: String) {
        self.app = app
        self.verifier = verifier
        self.state = state
    }

    static func random() -> String {
        // SystemRandomNumberGenerator is cryptographically secure on Apple platforms.
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public var authorizeURL: URL {
        var url = URLComponents(url: app.server.appending(path: "oauth/authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: app.clientID),
            URLQueryItem(name: "redirect_uri", value: OAuthApp.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "api"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return url.url!
    }

    /// The code from the address GitLab sent the browser back to.
    func code(from callback: URL) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw AppError(message: "GitLab didn't sign you in: \(value("error_description") ?? error)", isBug: false)
        }
        guard value("state") == state, let code = value("code") else {
            throw AppError(message: "GitLab's answer didn't belong to this sign-in. Try again.", isBug: false)
        }
        return code
    }

    /// Swaps the code from the callback for an OAuth token.
    public func token(callback: URL) async throws -> String {
        let body = try await app.post("oauth/token", [
            "client_id": app.clientID,
            "code": try code(from: callback),
            "grant_type": "authorization_code",
            "redirect_uri": OAuthApp.redirectURI,
            "code_verifier": verifier,
        ]) as? [String: Any] ?? [:]
        guard let token = body["access_token"] as? String else {
            throw GitLabError.http(status: 200, body: "unexpected response when signing in")
        }
        return token
    }
}
