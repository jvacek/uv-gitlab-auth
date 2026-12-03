import Foundation

/// The user's uv.toml already lists the registry, in a form that doesn't give uv the username.
public struct UVConfigConflict: Error, LocalizedError {
    public let path: URL
    /// The file as it is, and as Replace would write it.
    public let before: String
    public let after: String

    public var diff: [DiffLine] { Diff.lines(before, after) }
    public var errorDescription: String? { "\(path.path) already has an index for this registry." }
}

/// The two settings in the user's uv.toml that let every project find the token.
///
/// uv's keychain store is a preview feature; without it uv reads its plaintext file instead.
/// The keychain entry is keyed by username, so uv only finds it when it knows the index's
/// username. An explicit index in the user config tells it, for every project that uses this
/// URL, without becoming a place uv looks for packages in other projects.
public enum UVConfig {
    public static let nativeAuth = "native-auth"
    public static let indexName = "uv-gitlab-auth"

    public static var defaultPath: URL {
        let configHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config")
        return configHome.appending(path: "uv/uv.toml")
    }

    public static func entry(for index: URL) -> String {
        "[[index]]\nname = \"\(indexName)\"\nurl = \"\(usernameURL(for: index))\"\nexplicit = true\n"
    }

    /// Adds what's missing to the file. Returns whether it changed anything.
    @discardableResult
    public static func configure(path: URL, index: URL) throws -> Bool {
        let text = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
        let result = try configured(text, index: index, path: path)
        guard result != text else { return false }
        try write(result, to: path)
        return true
    }

    /// Edits the user's own entry for this registry in place: the username goes into its URL, it
    /// becomes explicit, and gets a name if it has none, which uv requires of an explicit index.
    /// Everything else in it stays as it is.
    public static func fix(path: URL, index: URL) throws {
        let text = try String(contentsOf: path, encoding: .utf8)
        try write(try configured(fixedIndex(text, index: index), index: index, path: path), to: path)
    }

    static func configured(_ original: String, index: URL, path: URL) throws -> String {
        var text = original
        let found = scan(text)
        let index = index.withoutUserInfo

        if !found.nativeAuth {
            if found.hasPreviewFeatures {
                throw AppError(message: "Add \"\(nativeAuth)\" to preview-features in \(path.path), then try again.")
            }
            // Top-level keys must come before the first table, so the line goes first.
            text = "preview-features = [\"\(nativeAuth)\"]\n" + text
        }

        let sameURL = found.indexes.filter { isSame($0.url, index) }
        if sameURL.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = trimmed.isEmpty ? entry(for: index) : trimmed + "\n\n" + entry(for: index)
        } else if !sameURL.contains(where: { $0.url.contains("\(UV.username)@") && $0.explicit && $0.named }) {
            let after = try configured(fixedIndex(original, index: index), index: index, path: path)
            throw UVConfigConflict(path: path, before: original, after: after)
        }
        return text
    }

    static func fixedIndex(_ text: String, index: URL) -> String {
        var lines = text.components(separatedBy: "\n")
        let url = usernameURL(for: index)
        // Bottom up, and within a block, so each insert leaves the line numbers still to use intact.
        for block in scan(text).indexes.reversed() where isSame(block.url, index) {
            let keyIndent = indent(of: lines[block.urlLine!])
            lines[block.urlLine!] = keyIndent + "url = \"\(url)\""
            if let line = block.explicitLine {
                lines[line] = indent(of: lines[line]) + "explicit = true"
            } else {
                lines.insert(keyIndent + "explicit = true", at: block.lines.upperBound)
            }
            if !block.named {
                lines.insert(keyIndent + "name = \"\(indexName)\"", at: block.lines.lowerBound + 1)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Ignores the username and a trailing slash, which uv ignores too.
    private static func isSame(_ url: String, _ index: URL) -> Bool {
        func key(_ url: URL) -> String {
            var text = url.withoutUserInfo.absoluteString
            while text.hasSuffix("/") { text.removeLast() }
            return text
        }
        return URL(string: url).map(key) == key(index)
    }

    private static func usernameURL(for index: URL) -> String {
        index.withoutUserInfo.absoluteString.replacingOccurrences(of: "://", with: "://\(UV.username)@")
    }

    private static func indent(of line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }

    private static func write(_ text: String, to path: URL) throws {
        // An atomic write replaces a symlink with a file, which breaks dotfile managers.
        let path = path.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: path, atomically: true, encoding: .utf8)
    }

    struct Index {
        var url = ""
        var explicit = false
        var named = false
        var urlLine: Int?
        var explicitLine: Int?
        /// From the [[index]] line to the last key of the block.
        var lines: Range<Int> = 0..<0
    }

    struct Scan {
        var nativeAuth = false
        var hasPreviewFeatures = false
        var indexes: [Index] = []
    }

    /// Reads just the keys this cares about. Not a TOML parser: it handles the plain
    /// `key = value` lines uv's own docs use, which is what these settings look like.
    static func scan(_ text: String) -> Scan {
        var scan = Scan()
        var table: String? = nil
        var pendingArray: String? = nil

        for (number, rawLine) in text.components(separatedBy: "\n").enumerated() {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)  // and the \r of CRLF files
            if let pending = pendingArray {
                pendingArray = pending + line
                if line.contains("]") {
                    if pendingArray!.contains("\"\(nativeAuth)\"") { scan.nativeAuth = true }
                    pendingArray = nil
                }
                continue
            }
            if line.isEmpty { continue }
            if line == "[[index]]" {
                table = "index"
                scan.indexes.append(Index(lines: number..<number + 1))
                continue
            }
            if line.hasPrefix("[") {
                table = line
                continue
            }
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { continue }
            let (key, value) = (pair[0], pair[1])
            if table == "index" {
                scan.indexes[scan.indexes.count - 1].lines = scan.indexes[scan.indexes.count - 1].lines.lowerBound..<number + 1
            }

            switch (table, key) {
            case (nil, "preview"):
                if value == "true" { scan.nativeAuth = true }
            case (nil, "preview-features"):
                scan.hasPreviewFeatures = true
                if value.contains("\"\(nativeAuth)\"") { scan.nativeAuth = true }
                if value.hasPrefix("[") && !value.contains("]") { pendingArray = value }
            case ("index", "url"):
                scan.indexes[scan.indexes.count - 1].url = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                scan.indexes[scan.indexes.count - 1].urlLine = number
            case ("index", "name"):
                scan.indexes[scan.indexes.count - 1].named = true
            case ("index", "explicit"):
                scan.indexes[scan.indexes.count - 1].explicit = value == "true"
                scan.indexes[scan.indexes.count - 1].explicitLine = number
            default:
                break
            }
        }
        return scan
    }
}
