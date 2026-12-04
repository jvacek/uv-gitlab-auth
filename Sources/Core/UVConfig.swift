import Foundation

/// The user's uv.toml already lists the registry, in a form that doesn't give uv the username.
public struct UVConfigConflict: Error, LocalizedError {
    public let path: URL
    /// The file as it is, and as Replace would write it.
    public let before: String
    public let after: String
    /// The entry holds a token in plain text, which Replace takes out.
    public let removesToken: Bool

    public var diff: [DiffLine] { Diff.lines(before, after) }
    public var errorDescription: String? { "\(path.path) already has an index for this registry." }
}

/// The two settings in the user's uv.toml that let every project find the token.
///
/// uv's keychain store is a preview feature; without it uv reads its plaintext file instead.
/// The keychain entry is keyed by username, so uv only finds it when it knows the index's
/// username. An explicit index in the user config tells it, for every project that uses this
/// URL, without becoming a place uv looks for packages in other projects.
///
/// Edits go in at exact positions, so the rest of the file keeps its comments, quotes, order
/// and line endings.
public enum UVConfig {
    public static let nativeAuth = "native-auth"
    public static let indexName = "uv-gitlab-auth"

    public static var defaultPath: URL {
        let configHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config")
        return configHome.appending(path: "uv/uv.toml")
    }

    public static func entry(for index: URL, newline: String = "\n") -> String {
        ["[[index]]", "name = \"\(indexName)\"", "url = \(quoted(usernameURL(for: index)))", "explicit = true", ""]
            .joined(separator: newline)
    }

    /// A TOML basic string. Escaped, so no value can end the string early or start a line of its own.
    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// In the quotes `quote` stands for, when a TOML literal string can hold the text as it is.
    private static func quoted(_ text: String, like quote: String) -> String {
        let literalSafe = quote == "'" && !text.unicodeScalars.contains { $0 == "'" || $0.value < 0x20 || $0.value == 0x7F }
        return literalSafe ? "'\(text)'" : quoted(text)
    }

    /// Adds what's missing to the file. Returns whether it changed anything.
    ///
    /// `validate` sees the new text before it's written and throws to keep the file as it is.
    @discardableResult
    public static func configure(path: URL, index: URL, validate: (String) throws -> Void = { _ in }) throws -> Bool {
        let text = try read(path)
        let result = try configured(text, index: index, path: path)
        guard result != text else { return false }
        try validate(result)
        try write(result, to: path)
        return true
    }

    /// Edits the user's own entry for this registry in place: the username goes into its URL, it
    /// becomes explicit, and gets a name if it has none, which uv requires of an explicit index.
    /// Everything else in it stays as it is.
    public static func fix(path: URL, index: URL, validate: (String) throws -> Void = { _ in }) throws {
        let text = try read(path)
        let result = try configured(fixedIndex(text, index: index, path: path), index: index, path: path)
        try validate(result)
        try write(result, to: path)
    }

    static func configured(_ original: String, index: URL, path: URL) throws -> String {
        let index = index.withoutUserInfo
        let text = try withNativeAuth(original, path: path)
        let found = try scan(text, path: path)
        let newline = text.contains("\r\n") ? "\r\n" : "\n"

        let sameURL = found.indexes.filter { isSame($0.url, index) }
        if !sameURL.isEmpty {
            guard sameURL.contains(where: isReady) else {
                let after = try configured(fixedIndex(original, index: index, path: path), index: index, path: path)
                throw UVConfigConflict(path: path, before: original, after: after, removesToken: sameURL.contains(where: hasPassword))
            }
            return text
        }
        // The entry this app added for a registry used before: it moves to this one.
        if let own = found.indexes.first(where: { $0.name == indexName }) {
            return apply(edits(making: own, point: index, in: text, newline: newline), to: text)
        }
        // A file that lists indexes as `index = [...]` can't also have a `[[index]]` block.
        if let array = found.indexArray {
            let inline = "{ name = \"\(indexName)\", url = \(quoted(usernameURL(for: index))), explicit = true }"
            return apply([appending(inline, to: array, in: text, newline: newline)], to: text)
        }
        let trimmed = String(text.reversed().drop { $0.isWhitespace }.reversed())
        return trimmed.isEmpty ? entry(for: index, newline: newline) : trimmed + newline + newline + entry(for: index, newline: newline)
    }

    /// An entry uv can use as it is: the username in its URL, explicit, and named. One with a
    /// password isn't: the token belongs in the keychain, and uv would keep sending the one written
    /// here after renewal revoked it.
    private static func isReady(_ entry: TOMLScan.Index) -> Bool {
        URL(string: entry.url)?.user == UV.username && !hasPassword(entry) && entry.explicit && entry.name != nil
    }

    private static func hasPassword(_ entry: TOMLScan.Index) -> Bool {
        URL(string: entry.url)?.password?.isEmpty == false
    }

    static func withNativeAuth(_ text: String, path: URL) throws -> String {
        let found = try scan(text, path: path)
        if found.nativeAuth { return text }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let setting = "preview-features = [\"\(nativeAuth)\"]"
        if let features = found.previewFeatures {
            return apply([appending("\"\(nativeAuth)\"", to: features, in: text, newline: newline)], to: text)
        }
        if found.previewFeaturesOther {
            throw AppError(message: "Add \"\(nativeAuth)\" to preview-features in \(path.path), then try again.", isBug: false)
        }
        // `preview = false` is what uv does anyway, and uv refuses it next to preview-features.
        if let off = found.previewOff {
            return apply([Edit(range: off, text: setting)], to: text)
        }
        // Top-level keys must come before the first table, so the line goes first.
        return apply([Edit(range: found.start..<found.start, text: setting + newline)], to: text)
    }

    static func fixedIndex(_ text: String, index: URL, path: URL) throws -> String {
        let found = try scan(text, path: path)
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let index = index.withoutUserInfo
        return apply(found.indexes.filter { isSame($0.url, index) }.flatMap {
            edits(making: $0, point: index, in: text, newline: newline)
        }, to: text)
    }

    private static func scan(_ text: String, path: URL) throws -> TOMLScan {
        do {
            return try TOMLScan(text)
        } catch {
            throw AppError(message: "\(path.path) isn't valid TOML (line \(error.line)). Fix it, then try again.", isBug: false)
        }
    }

    // MARK: Edits

    struct Edit {
        var range: Range<Int>
        var text: String
    }

    /// Turns an entry into one uv can use for this registry, keeping its quote style.
    private static func edits(making entry: TOMLScan.Index, point index: URL, in text: String, newline: String) -> [Edit] {
        let bytes = Array(text.utf8)
        var edits: [Edit] = []
        if let span = entry.urlSpan {
            let quote = bytes[span.lowerBound] == UInt8(ascii: "'") ? "'" : "\""
            edits.append(Edit(range: span, text: quoted(usernameURL(for: index), like: quote)))
        }
        switch entry.place {
        case .table(let headerLineEnd, let lastLineEnd, let indent):
            if let span = entry.explicitSpan {
                edits.append(Edit(range: span, text: "true"))
            } else {
                edits.append(Edit(range: lastLineEnd..<lastLineEnd, text: newline + indent + "explicit = true"))
            }
            if entry.name == nil {
                edits.append(Edit(range: headerLineEnd..<headerLineEnd, text: newline + indent + "name = \"\(indexName)\""))
            }
        case .inline(let open, let close):
            if let span = entry.explicitSpan {
                edits.append(Edit(range: span, text: "true"))
            } else {
                var end = close
                while end > open + 1, bytes[end - 1] == UInt8(ascii: " ") { end -= 1 }
                edits.append(Edit(range: end..<end, text: ", explicit = true"))
            }
            if entry.name == nil {
                var start = open + 1
                while start < close, bytes[start] == UInt8(ascii: " ") { start += 1 }
                edits.append(Edit(range: start..<start, text: "name = \"\(indexName)\", "))
            }
        }
        return edits
    }

    /// Adds a value at the end of an array, in the array's own layout.
    private static func appending(_ value: String, to array: TOMLScan.Array, in text: String, newline: String) -> Edit {
        guard let last = array.lastElementEnd else {
            return Edit(range: array.open + 1..<array.open + 1, text: value)
        }
        guard let comma = array.trailingComma else {
            return Edit(range: last..<last, text: ", " + value)
        }
        if array.multiline {
            // After the comma's line, so a comment on it stays with the element before.
            let bytes = Array(text.utf8)
            var end = comma
            while end < bytes.count, bytes[end] != UInt8(ascii: "\n") { end += 1 }
            if end > comma, bytes[end - 1] == UInt8(ascii: "\r") { end -= 1 }
            return Edit(range: end..<end, text: newline + array.elementIndent + value + ",")
        }
        return Edit(range: comma + 1..<comma + 1, text: " " + value + ",")
    }

    /// Applies edits at UTF-8 offsets, from the end so earlier offsets stay valid.
    static func apply(_ edits: [Edit], to text: String) -> String {
        var bytes = Array(text.utf8)
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            bytes.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: URLs

    /// Ignores the username, a trailing slash and the case of the scheme and host, as uv does.
    private static func isSame(_ url: String, _ index: URL) -> Bool {
        func key(_ url: URL) -> String? {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.user = nil
            parts.password = nil
            parts.scheme = parts.scheme?.lowercased()
            parts.host = parts.host?.lowercased()
            while parts.path.hasSuffix("/") { parts.path.removeLast() }
            return parts.string
        }
        guard let url = URL(string: url) else { return false }
        return key(url) == key(index)
    }

    private static func usernameURL(for index: URL) -> String {
        index.withoutUserInfo.absoluteString.replacingOccurrences(of: "://", with: "://\(UV.username)@")
    }

    // MARK: Files

    /// No file is the same as an empty one. A file that can't be read is left alone.
    private static func read(_ path: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: path.path) else { return "" }
        do {
            return try String(contentsOf: path, encoding: .utf8)
        } catch {
            throw AppError(message: "Couldn't read \(path.path) as text: \(error.localizedDescription)")
        }
    }

    private static func write(_ text: String, to path: URL) throws {
        // An atomic write replaces a symlink with a file, which breaks dotfile managers.
        let path = path.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: path, atomically: true, encoding: .utf8)
    }
}
