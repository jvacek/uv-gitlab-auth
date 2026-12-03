import Foundation

/// The parts of a uv.toml that `UVConfig` reads and edits, with where each sits in the file.
///
/// It reads all of TOML's syntax (every kind of string, comments, arrays, inline tables, dotted
/// and quoted keys) so none of it can fool it, but keeps only what uv-gitlab-auth needs.
/// Positions are UTF-8 byte offsets, so an edit changes those bytes and nothing around them.
struct TOMLScan {
    struct Array {
        var open: Int
        var close: Int
        var lastElementEnd: Int?
        /// A comma after the last element.
        var trailingComma: Int?
        var multiline: Bool
        var elementIndent: String
    }

    struct Index {
        enum Place {
            /// A `[[index]]` block: where its header line ends, and where its last key's line ends.
            case table(headerLineEnd: Int, lastLineEnd: Int, indent: String)
            /// `{ ... }` in `index = [...]`.
            case inline(open: Int, close: Int)
        }

        var place: Place
        var url = ""
        var urlSpan: Range<Int>?
        var name: String?
        var explicit = false
        var explicitSpan: Range<Int>?
    }

    var nativeAuth = false
    /// `preview-features = [...]` at the top level.
    var previewFeatures: Array?
    /// `preview-features` set to something other than an array.
    var previewFeaturesOther = false
    /// `preview = false`, which uv refuses next to `preview-features`.
    var previewOff: Range<Int>?
    var indexes: [Index] = []
    /// `index = [...]` at the top level, which rules out adding a `[[index]]` block.
    var indexArray: Array?
    /// Where the content starts, after a byte order mark.
    var start = 0

    struct ParseError: Error {
        let line: Int
    }

    init(_ text: String) throws(ParseError) {
        var parser = Parser(bytes: Swift.Array(text.utf8))
        try parser.document(into: &self)
    }
}

private indirect enum Value {
    case string(String, Range<Int>)
    case array([Value], TOMLScan.Array)
    case table([(key: [String], value: Value)], open: Int, close: Int)
    /// Numbers, booleans and dates, as written.
    case other(String, Range<Int>)
}

private struct Parser {
    let bytes: [UInt8]
    var i = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    func peek(_ offset: Int = 0) -> UInt8? {
        i + offset < bytes.count ? bytes[i + offset] : nil
    }

    func error() -> TOMLScan.ParseError {
        TOMLScan.ParseError(line: bytes[..<min(i, bytes.count)].filter { $0 == newline }.count + 1)
    }

    mutating func expect(_ char: UInt8) throws(TOMLScan.ParseError) {
        guard peek() == char else { throw error() }
        i += 1
    }

    mutating func skipSpaces() {
        while let c = peek(), c == space || c == tab { i += 1 }
    }

    mutating func skipComment() {
        guard peek() == hash else { return }
        while let c = peek(), c != newline { i += 1 }
    }

    /// Spaces, line breaks and comments: what may sit between statements or array elements.
    mutating func skipBlank() {
        while let c = peek() {
            if c == space || c == tab || c == newline || c == carriageReturn {
                i += 1
            } else if c == hash {
                skipComment()
            } else {
                return
            }
        }
    }

    /// Just before the line break of the line `position` is on, so past any comment.
    func lineEnd(from position: Int) -> Int {
        var p = position
        while p < bytes.count, bytes[p] != newline { p += 1 }
        if p > position, bytes[p - 1] == carriageReturn { p -= 1 }
        return p
    }

    func indent(before position: Int) -> String {
        var p = position
        while p > 0, bytes[p - 1] != newline { p -= 1 }
        return String(decoding: bytes[p..<position].prefix { $0 == space || $0 == tab }, as: UTF8.self)
    }

    mutating func endOfLine() throws(TOMLScan.ParseError) {
        skipSpaces()
        skipComment()
        guard peek() == nil || peek() == newline || (peek() == carriageReturn && peek(1) == newline) else { throw error() }
    }

    mutating func document(into scan: inout TOMLScan) throws(TOMLScan.ParseError) {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
        scan.start = i
        var table: [String] = []
        var inIndexBlock = false

        while true {
            skipBlank()
            guard let c = peek() else { return }
            if c == openBracket {
                let isArray = peek(1) == openBracket
                i += isArray ? 2 : 1
                skipSpaces()
                table = try key()
                try expect(closeBracket)
                if isArray { try expect(closeBracket) }
                inIndexBlock = isArray && table == ["index"]
                if inIndexBlock {
                    let end = lineEnd(from: i)
                    scan.indexes.append(.init(place: .table(headerLineEnd: end, lastLineEnd: end, indent: "")))
                }
                try endOfLine()
                continue
            }

            let start = i
            let path = try key()
            try expect(equals)
            skipSpaces()
            let value = try self.value()
            let end = i
            try endOfLine()

            if table.isEmpty {
                record(root: path, value, span: start..<end, into: &scan)
            } else if inIndexBlock {
                let last = scan.indexes.count - 1
                Self.record(path, value, into: &scan.indexes[last])
                if case .table(let header, _, _) = scan.indexes[last].place {
                    scan.indexes[last].place = .table(headerLineEnd: header, lastLineEnd: lineEnd(from: end), indent: indent(before: start))
                }
            }
        }
    }

    func record(root path: [String], _ value: Value, span: Range<Int>, into scan: inout TOMLScan) {
        switch (path, value) {
        case (["preview"], .other(let raw, _)):
            if raw == "true" { scan.nativeAuth = true } else { scan.previewOff = span }
        case (["preview-features"], .array(let elements, let array)):
            scan.previewFeatures = array
            if elements.contains(where: { if case .string(UVConfig.nativeAuth, _) = $0 { true } else { false } }) {
                scan.nativeAuth = true
            }
        case (["preview-features"], _):
            scan.previewFeaturesOther = true
        case (["index"], .array(let elements, let array)):
            scan.indexArray = array
            for case .table(let pairs, let open, let close) in elements {
                var index = TOMLScan.Index(place: .inline(open: open, close: close))
                for pair in pairs { Self.record(pair.key, pair.value, into: &index) }
                scan.indexes.append(index)
            }
        default:
            break
        }
    }

    static func record(_ path: [String], _ value: Value, into index: inout TOMLScan.Index) {
        switch (path, value) {
        case (["url"], .string(let url, let span)):
            index.url = url
            index.urlSpan = span
        case (["name"], .string(let name, _)):
            index.name = name
        case (["explicit"], .other(let raw, let span)):
            index.explicit = raw == "true"
            index.explicitSpan = span
        default:
            break
        }
    }

    mutating func key() throws(TOMLScan.ParseError) -> [String] {
        var parts: [String] = []
        while true {
            skipSpaces()
            if peek() == doubleQuote || peek() == singleQuote {
                guard case .string(let part, _) = try string() else { throw error() }
                parts.append(part)
            } else {
                let start = i
                while let c = peek(), isBare(c) { i += 1 }
                guard i > start else { throw error() }
                parts.append(String(decoding: bytes[start..<i], as: UTF8.self))
            }
            skipSpaces()
            guard peek() == dot else { return parts }
            i += 1
        }
    }

    mutating func value() throws(TOMLScan.ParseError) -> Value {
        switch peek() {
        case doubleQuote, singleQuote: return try string()
        case openBracket: return try array()
        case openBrace: return try inlineTable()
        default:
            let start = i
            while let c = peek(), ![comma, closeBracket, closeBrace, newline, carriageReturn, hash].contains(c) { i += 1 }
            var end = i
            while end > start, bytes[end - 1] == space || bytes[end - 1] == tab { end -= 1 }
            guard end > start else { throw error() }
            i = end
            return .other(String(decoding: bytes[start..<end], as: UTF8.self), start..<end)
        }
    }

    mutating func string() throws(TOMLScan.ParseError) -> Value {
        let start = i
        let quote = bytes[i]
        let literal = quote == singleQuote
        let multiline = peek(1) == quote && peek(2) == quote
        i += multiline ? 3 : 1
        var out: [UInt8] = []
        while true {
            guard let c = peek() else { throw error() }
            if c == quote, !multiline || (peek(1) == quote && peek(2) == quote) {
                i += multiline ? 3 : 1
                // A multi-line string may end in up to two more quotes of its own.
                while multiline, peek() == quote { out.append(quote); i += 1 }
                return .string(String(decoding: out, as: UTF8.self), start..<i)
            }
            if !multiline, c == newline { throw error() }
            i += 1
            guard c == backslash, !literal else { out.append(c); continue }
            guard let escaped = peek() else { throw error() }
            i += 1
            switch escaped {
            case ascii("n"): out.append(newline)
            case ascii("t"): out.append(tab)
            case ascii("r"): out.append(carriageReturn)
            case ascii("u"), ascii("U"):
                let length = escaped == ascii("u") ? 4 : 8
                guard i + length <= bytes.count,
                      let code = UInt32(String(decoding: bytes[i..<i + length], as: UTF8.self), radix: 16),
                      let scalar = Unicode.Scalar(code) else { throw error() }
                out.append(contentsOf: Swift.Array(String(scalar).utf8))
                i += length
            case newline, carriageReturn, space, tab:
                // In a multi-line string, a backslash at the end of a line drops the break and the
                // whitespace after it.
                guard multiline else { throw error() }
                while let c = peek(), [space, tab, newline, carriageReturn].contains(c) { i += 1 }
            default:
                out.append(escaped)
            }
        }
    }

    mutating func array() throws(TOMLScan.ParseError) -> Value {
        let open = i
        i += 1
        var elements: [Value] = []
        var lastEnd: Int?
        var trailingComma: Int?
        var first: Int?
        while true {
            skipBlank()
            guard let c = peek() else { throw error() }
            if c == closeBracket { break }
            if first == nil { first = i }
            elements.append(try value())
            lastEnd = i
            trailingComma = nil
            skipBlank()
            if peek() == comma {
                trailingComma = i
                i += 1
            } else if peek() != closeBracket {
                throw error()
            }
        }
        let close = i
        i += 1
        return .array(elements, TOMLScan.Array(
            open: open, close: close, lastElementEnd: lastEnd, trailingComma: trailingComma,
            multiline: bytes[open..<close].contains(newline),
            elementIndent: first.map { indent(before: $0) } ?? ""
        ))
    }

    mutating func inlineTable() throws(TOMLScan.ParseError) -> Value {
        let open = i
        i += 1
        var pairs: [(key: [String], value: Value)] = []
        while true {
            skipBlank()
            guard let c = peek() else { throw error() }
            if c == closeBrace { break }
            let path = try key()
            try expect(equals)
            skipSpaces()
            pairs.append((path, try value()))
            skipBlank()
            if peek() == comma { i += 1 } else if peek() != closeBrace { throw error() }
        }
        let close = i
        i += 1
        return .table(pairs, open: open, close: close)
    }

    func isBare(_ c: UInt8) -> Bool {
        (ascii("a")...ascii("z")).contains(c) || (ascii("A")...ascii("Z")).contains(c)
            || (ascii("0")...ascii("9")).contains(c) || c == ascii("_") || c == ascii("-")
    }
}

private func ascii(_ c: Character) -> UInt8 { c.asciiValue! }
private let space = ascii(" ")
private let tab = ascii("\t")
private let newline = ascii("\n")
private let carriageReturn = ascii("\r")
private let hash = ascii("#")
private let comma = ascii(",")
private let dot = ascii(".")
private let equals = ascii("=")
private let backslash = ascii("\\")
private let doubleQuote = ascii("\"")
private let singleQuote = ascii("'")
private let openBracket = ascii("[")
private let closeBracket = ascii("]")
private let openBrace = ascii("{")
private let closeBrace = ascii("}")
