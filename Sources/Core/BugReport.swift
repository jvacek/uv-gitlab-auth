import Foundation

/// A new GitHub issue filled in with an error and the versions involved. The user reads it in
/// the browser before anything is sent.
public enum BugReport {
    static let newIssue = "https://github.com/jvacek/uv-gitlab-auth/issues/new"
    /// GitHub refuses longer links to a new issue.
    static let maxURL = 8000

    /// Whether the error may be the app's fault, so worth reporting. A rejected token, a typo in the
    /// server address, a dropped connection or GitLab being down are not, and the user can act on them.
    public static func isBug(_ error: Error) -> Bool {
        switch error {
        case let error as AppError: error.isBug
        case GitLabError.http(let status, _): status < 500
        case is GitLabError, is URLError, is RenewalInProgress: false
        default: true
        }
    }

    /// `secrets` are taken out of the message word for word, on top of anything shaped like a token.
    public static func url(message: String, app: String, macOS: String, uv: String?, secrets: [String] = [],
                           home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> URL {
        var message = redacted(message, secrets: secrets).replacingOccurrences(of: home, with: "~")
        let title = message.split(separator: "\n").first.map { String($0.prefix(80)) } ?? "Error"
        while true {
            let body = """
                ### What happened

                <!-- What were you doing when this showed up? -->

                ### Error

                ```
                \(message)
                ```

                ### Versions

                - uv GitLab Auth \(app)
                - macOS \(macOS)
                - \(uv ?? "uv not found")
                """
            let url = "\(newIssue)?title=\(encode(title))&body=\(encode(body))"
            // The start of an error says the most, so a long one loses its end.
            if url.count <= maxURL || message.count <= 1 { return URL(string: url)! }
            message = String(message.prefix(message.count * 3 / 4)) + "…"
        }
    }

    /// Takes out GitLab tokens, by their prefixes, and OAuth tokens, which are 64 hex characters.
    /// A server can use a prefix of its own, which is what `secrets` covers.
    static func redacted(_ text: String, secrets: [String] = []) -> String {
        var text = secrets.filter { $0.count >= 8 }.reduce(text) { $0.replacingOccurrences(of: $1, with: "[token]") }
        text.replace(/\bgl(?:pat|oas|dt|rt|rtr|cbt|ptt|ft|imt|agent|soat|ffct|wt)-[A-Za-z0-9_.\-]{8,}/, with: "[token]")
        text.replace(/\b[0-9a-fA-F]{64}\b/, with: "[token]")
        return text
    }

    /// URLQueryItem leaves "+" as is, which GitHub reads as a space.
    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed)!
    }
}
