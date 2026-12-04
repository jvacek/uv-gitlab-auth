import Foundation
import Testing

@testable import Core

let index = URL(string: "https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple")!
let today = Day.parse("2026-12-01")!

func info(expires: String?) -> TokenInfo {
    TokenInfo(scopes: ["read_api", "self_rotate"], expiresAt: expires.flatMap(Day.parse))
}

func temporaryFile(_ content: String? = nil) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/uv.toml")
    if let content {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
    return url
}

/// Has the uv on PATH parse the file, so a config uv rejects can't pass on matching strings alone.
/// Without uv it passes locally, but CI must have it.
func expectUVAccepts(_ path: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let process = Process()
    let errors = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = ["uv", "--config-file", path.path, "--offline", "tool", "dir"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    try process.run()
    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    if process.terminationStatus == 127 && ProcessInfo.processInfo.environment["CI"] == nil { return }
    #expect(process.terminationStatus == 0, "uv rejected the config: \(message)", sourceLocation: sourceLocation)
}

@Suite struct URLs {
    @Test(arguments: [
        ("https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple", "https://gitlab.com/api/v4"),
        ("https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple", "https://gitlab.com/api/v4"),
        ("https://git.example.com:8443/gitlab/api/v4/projects/7/packages/pypi/simple", "https://git.example.com:8443/gitlab/api/v4"),
    ])
    func apiURL(index: String, expected: String) throws {
        #expect(try GitLab(indexURL: URL(string: index)!).api.absoluteString == expected)
    }

    @Test func keepsThePortAndPathOfTheServer() throws {
        let gitlab = try GitLab(indexURL: URL(string: "https://git.example.com:8443/gitlab/api/v4/groups/7/-/packages/pypi/simple")!)
        #expect(gitlab.server == "https://git.example.com:8443/gitlab")
        #expect(gitlab.newTokenURL(description: "").absoluteString.hasPrefix("https://git.example.com:8443/gitlab/-/user_settings/"))
    }

    @Test func prefillsTheTokenForm() throws {
        let url = try GitLab(server: URL(string: "https://gitlab.com")!).newTokenURL(description: "uv on Jo's Mac & more")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "description" }?.value == "uv on Jo's Mac & more")
        #expect(query.first { $0.name == "scopes" }?.value == "read_api,self_rotate")
    }

    @Test func refusesPlainHTTP() {
        #expect(throws: GitLabError.self) { try GitLab(server: URL(string: "http://gitlab.com")!) }
        #expect(throws: GitLabError.self) { try GitLab(indexURL: URL(string: "http://gitlab.com/api/v4/groups/1/-/packages/pypi/simple")!) }
    }

    @Test func rejectsOtherRegistries() {
        #expect(throws: GitLabError.self) { try GitLab(indexURL: URL(string: "https://pypi.org/simple")!) }
    }
}

@Suite struct Scopes {
    @Test(arguments: [
        (["read_api", "self_rotate"], [String]()),
        (["api"], []),
        (["read_api"], ["self_rotate"]),
        (["self_rotate", "read_repository"], ["read_api"]),
    ])
    func missingScopes(scopes: [String], missing: [String]) {
        #expect(TokenInfo(scopes: Set(scopes), expiresAt: nil).missingScopes == missing)
    }

    @Test func fineGrainedTokenWithEverything() {
        let all = Set(TokenInfo.groupPermissions + TokenInfo.userPermissions)
        #expect(TokenInfo(scopes: ["granular"], permissions: all, expiresAt: nil).missingScopes.isEmpty)
    }

    @Test func fineGrainedTokenWithoutRotate() {
        let info = TokenInfo(scopes: ["granular"], permissions: ["read_package", "read_group", "read_personal_access_token"], expiresAt: nil)
        #expect(info.missingScopes == ["rotate_personal_access_token"])
    }

    @Test func trustsAFineGrainedTokenGitLabDoesntDescribe() {
        #expect(TokenInfo(scopes: ["granular"], permissions: nil, expiresAt: nil).missingScopes.isEmpty)
    }

    @Test(arguments: [
        (["read_api", "self_rotate"], [String]()),
        (["api"], ["api"]),
        (["write_repository", "read_api", "self_rotate", "sudo"], ["sudo", "write_repository"]),
        (["granular"], []),
    ])
    func extraScopes(scopes: [String], extra: [String]) {
        #expect(TokenInfo(scopes: Set(scopes), expiresAt: nil).extraScopes == extra)
    }
}

@Suite struct TOMLStrings {
    @Test(arguments: [
        ("https://__token__@gitlab.com/x", #""https://__token__@gitlab.com/x""#),
        (#"a"b\c"#, #""a\"b\\c""#),
        ("a\nb\u{1}", #""a\nb\u0001""#),
    ])
    func quotes(text: String, quoted: String) {
        #expect(UVConfig.quoted(text) == quoted)
    }

    @Test func entryStaysOneValue() throws {
        let odd = try #require(URL(string: "https://gitlab.example.com/a'b/api/v4/groups/1/-/packages/pypi/simple"))
        let scan = try TOMLScan(UVConfig.entry(for: odd))
        #expect(scan.indexes.map(\.url) == ["https://__token__@gitlab.example.com/a'b/api/v4/groups/1/-/packages/pypi/simple"])
    }
}

@Suite struct OAuth {
    let signIn = SignIn(app: OAuthApp(server: URL(string: "https://gitlab.com")!, clientID: "app-id"), verifier: "v", state: "s")

    /// The example from RFC 7636, appendix B.
    @Test func pkceChallenge() {
        #expect(SignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func randomValuesAreURLSafe() {
        let value = SignIn.random()
        #expect(value.count == 43)
        #expect(value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    @Test func authorizeURL() throws {
        let url = try #require(URLComponents(url: signIn.authorizeURL, resolvingAgainstBaseURL: false))
        #expect(url.host == "gitlab.com" && url.path == "/oauth/authorize")
        let items = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == [
            "client_id": "app-id", "redirect_uri": "uv-gitlab-auth://oauth/callback", "response_type": "code",
            "scope": "api", "state": "s", "code_challenge": SignIn.challenge("v"), "code_challenge_method": "S256",
        ])
    }

    @Test func readsTheCode() throws {
        #expect(try signIn.code(from: URL(string: "uv-gitlab-auth://oauth/callback?code=abc&state=s")!) == "abc")
    }

    @Test(arguments: [
        "uv-gitlab-auth://oauth/callback?code=abc&state=other",
        "uv-gitlab-auth://oauth/callback?code=abc",
        "uv-gitlab-auth://oauth/callback?error=access_denied&error_description=The+resource+owner+denied&state=s",
    ])
    func refusesOtherAnswers(callback: String) {
        #expect(throws: AppError.self) { try signIn.code(from: URL(string: callback)!) }
    }
}

@Suite struct Due {
    @Test(arguments: [
        ("2027-06-01", false),
        ("2027-01-31", false),
        ("2027-01-30", true),
        ("2026-12-02", true),
    ])
    func renewsWithin60DaysOfExpiry(expires: String, due: Bool) {
        #expect(Renewer.isDue(info(expires: expires), today: today) == due)
    }

    @Test func neverRenewsATokenWithoutExpiry() {
        #expect(!Renewer.isDue(info(expires: nil), today: today))
    }
}

final class FakeAPI: TokenAPI, @unchecked Sendable {
    let expires: String
    var rotatedTo: [Date] = []
    var rotateError: (any Error)?
    init(expires: String) { self.expires = expires }

    func tokenInfo(_ token: String) async throws -> TokenInfo { info(expires: expires) }
    func rotate(_ token: String, expiresAt: Date) async throws -> NewToken {
        if let rotateError { throw rotateError }
        rotatedTo.append(expiresAt)
        return NewToken(token: "new-token", expiresAt: expiresAt)
    }
}

final class FakeStore: CredentialStore, @unchecked Sendable {
    var stored: [String] = []
    var broken = false
    func readToken(index: URL) throws -> String { "old-token" }
    func storeToken(_ token: String, index: URL) throws {
        if broken { throw AppError(message: "keychain locked") }
        stored.append(token)
    }
}

@Suite struct Renewal {
    let rescue = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/unsaved-token")

    func renewer(_ api: FakeAPI = FakeAPI(expires: "2027-01-01"), store: FakeStore = FakeStore()) -> Renewer {
        Renewer(api: api, store: store, index: index, rescueFile: rescue)
    }

    func expectOnlyUserCanRead(_ url: URL) throws {
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test func skipsATokenWithTimeLeft() async throws {
        let api = FakeAPI(expires: "2027-06-01")
        let outcome = try await renewer(api).run(today: today)
        #expect(outcome == .notDue(expiresAt: Day.parse("2027-06-01")))
        #expect(api.rotatedTo.isEmpty)
    }

    @Test func storesTheNewToken() async throws {
        let store = FakeStore()
        _ = try await renewer(store: store).run(today: today)
        #expect(store.stored == ["new-token"])
    }

    @Test func forceRenewsFor180Days() async throws {
        let api = FakeAPI(expires: "2027-06-01")
        _ = try await renewer(api).run(today: today, force: true)
        #expect(api.rotatedTo == [Day.parse("2027-05-30")!])
    }

    @Test func keepsTheNewTokenWhenTheKeychainFails() async throws {
        let store = FakeStore()
        store.broken = true
        await #expect(throws: AppError.self) { try await renewer(store: store).run(today: today) }
        #expect(try String(contentsOf: rescue, encoding: .utf8) == "new-token")
        try expectOnlyUserCanRead(rescue)
    }

    /// The background run keeps URLError quiet as "offline", which a dropped rotate must not be.
    @Test func reportsAConnectionDroppedWhileRotating() async throws {
        let api = FakeAPI(expires: "2027-01-01")
        api.rotateError = URLError(.timedOut)
        await #expect(throws: AppError.self) { try await renewer(api).run(today: today) }
    }

    @Test func replacesAnOlderRescueFileAndLocksItDown() throws {
        try FileManager.default.createDirectory(at: rescue.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: rescue.path, contents: Data("an older, longer token".utf8),
                                       attributes: [.posixPermissions: 0o644])
        #expect(Renewer.writePrivately("new-token", to: rescue))
        #expect(try String(contentsOf: rescue, encoding: .utf8) == "new-token")
        try expectOnlyUserCanRead(rescue)
    }

    @Test func refusesToRunTwiceAtOnce() async throws {
        let api = FakeAPI(expires: "2027-01-01")
        let renewer = renewer(api)
        try FileManager.default.createDirectory(at: rescue.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = open(renewer.lockFile.path, O_CREAT | O_RDWR, 0o600)
        defer { close(other) }
        #expect(flock(other, LOCK_EX | LOCK_NB) == 0)

        await #expect(throws: RenewalInProgress.self) { try await renewer.run(today: today) }
        #expect(api.rotatedTo.isEmpty)
    }
}

@Suite struct Config {
    let entry = UVConfig.entry(for: index)
    let native = "preview-features = [\"native-auth\"]\n"

    @Test func createsTheFile() throws {
        let path = try temporaryFile()
        #expect(try UVConfig.configure(path: path, index: index))
        #expect(try String(contentsOf: path, encoding: .utf8) == native + "\n" + entry)
        try expectUVAccepts(path)
    }

    @Test func keepsExistingSettings() throws {
        let other = "[[index]]\nname = \"other\"\nurl = \"https://example.com/simple\"\n"
        let path = try temporaryFile(other)
        try UVConfig.configure(path: path, index: index)
        #expect(try String(contentsOf: path, encoding: .utf8) == native + other.trimmingCharacters(in: .newlines) + "\n\n" + entry)
        try expectUVAccepts(path)
    }

    @Test func writesThroughASymlink() throws {
        let target = try temporaryFile("")
        let link = try temporaryFile()
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try UVConfig.configure(path: link, index: index)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == native + "\n" + entry)
    }

    @Test(arguments: ["preview-features = [\"native-auth\"]\n", "preview = true\n", "preview-features = [\n  \"json-output\",\n  \"native-auth\",\n]\n"])
    func leavesAConfiguredFileAlone(enabled: String) throws {
        let path = try temporaryFile(enabled + "\n" + entry)
        #expect(try !UVConfig.configure(path: path, index: index))
    }

    @Test func matchesTheRegistryWithATrailingSlash() throws {
        let path = try temporaryFile(native + "\n" + entry.replacingOccurrences(of: "/simple\"", with: "/simple/\""))
        #expect(try !UVConfig.configure(path: path, index: index))
    }

    @Test func readsWindowsLineEndings() throws {
        let path = try temporaryFile((native + "\n" + entry).replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(try !UVConfig.configure(path: path, index: index))
    }

    static let plain = "https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple"
    static let user = "https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple"
    static let other = "https://gitlab.com/api/v4/groups/999/-/packages/pypi/simple"

    /// Files that can be set up without asking: what they become.
    @Test(arguments: [
        // Other preview features: native-auth joins them, in the list's own layout.
        ("preview-features = [\"json-output\"]\n",
         "preview-features = [\"json-output\", \"native-auth\"]\n\n" + UVConfig.entry(for: index)),
        ("preview-features = [\n  # mine\n  \"json-output\",\n]\n",
         "preview-features = [\n  # mine\n  \"json-output\",\n  \"native-auth\",\n]\n\n" + UVConfig.entry(for: index)),
        ("preview-features = []\n",
         "preview-features = [\"native-auth\"]\n\n" + UVConfig.entry(for: index)),
        // uv refuses preview next to preview-features, and false is its default anyway.
        ("preview = false  # not yet\n",
         "preview-features = [\"native-auth\"]  # not yet\n\n" + UVConfig.entry(for: index)),
        // Indexes as an inline array can't be followed by a [[index]] block.
        ("preview = true\nindex = [{ name = \"other\", url = \"\(other)\" }]\n",
         "preview = true\nindex = [{ name = \"other\", url = \"\(other)\" }, { name = \"uv-gitlab-auth\", url = \"\(user)\", explicit = true }]\n"),
        // The entry this app added for a registry used before moves to this one.
        ("preview = true\n[[index]]\nname = \"uv-gitlab-auth\"\nurl = \"\(other.replacingOccurrences(of: "://", with: "://__token__@"))\"\nexplicit = true\n",
         "preview = true\n[[index]]\nname = \"uv-gitlab-auth\"\nurl = \"\(user)\"\nexplicit = true\n"),
        // Top-level keys go before the first table.
        ("[pip]\nindex-url = \"\(other)\"\n",
         "preview-features = [\"native-auth\"]\n[pip]\nindex-url = \"\(other)\"\n\n" + UVConfig.entry(for: index)),
        // A # inside a string isn't a comment.
        ("preview = true\ncache-dir = \"/tmp/a#b\"\n",
         "preview = true\ncache-dir = \"/tmp/a#b\"\n\n" + UVConfig.entry(for: index)),
    ])
    func setsUpWithoutAsking(original: String, expected: String) throws {
        let path = try temporaryFile(original)
        #expect(try UVConfig.configure(path: path, index: index))
        #expect(try String(contentsOf: path, encoding: .utf8) == expected)
        #expect(try !UVConfig.configure(path: path, index: index))
        try expectUVAccepts(path)
    }

    /// Entries for this registry that need changing: what Update uv.toml makes of them.
    @Test(arguments: [
        // Spaces in the header, a comment on the URL, single quotes: all kept.
        ("preview = true\n[[ index ]]\nname = \"gitlab\"\nurl = '\(plain)'  # work\n",
         "preview = true\n[[ index ]]\nname = \"gitlab\"\nurl = '\(user)'  # work\nexplicit = true\n"),
        // The same registry, with the host in capitals.
        ("preview = true\n[[index]]\nname = \"gitlab\"\nurl = \"\(plain.replacingOccurrences(of: "gitlab.com", with: "GitLab.com"))\"\n",
         "preview = true\n[[index]]\nname = \"gitlab\"\nurl = \"\(user)\"\nexplicit = true\n"),
        // Inline, unnamed.
        ("preview = true\nindex = [{ url = \"\(plain)\" }]\n",
         "preview = true\nindex = [{ name = \"uv-gitlab-auth\", url = \"\(user)\", explicit = true }]\n"),
        // Windows line endings, unnamed and indented.
        ("preview = true\r\n[[index]]\r\n  url = \"\(plain)\"\r\n  explicit = false\r\n",
         "preview = true\r\n[[index]]\r\n  name = \"uv-gitlab-auth\"\r\n  url = \"\(user)\"\r\n  explicit = true\r\n"),
    ])
    func updatesAnEntryForTheRegistry(original: String, expected: String) throws {
        let path = try temporaryFile(original)
        let conflict = try #require(throws: UVConfigConflict.self) { try UVConfig.configure(path: path, index: index) }
        #expect(conflict.after == expected)
        try UVConfig.fix(path: path, index: index)
        #expect(try String(contentsOf: path, encoding: .utf8) == expected)
        #expect(try !UVConfig.configure(path: path, index: index))
        try expectUVAccepts(path)
    }

    @Test func takesOutATokenWrittenInPlainText() throws {
        let withToken = index.absoluteString.replacingOccurrences(of: "://", with: "://__token__:glpat-abcdefgh12345678@")
        let path = try temporaryFile("preview = true\n[[index]]\nname = \"gitlab\"\nurl = \"\(withToken)\"\nexplicit = true\n")
        let conflict = try #require(throws: UVConfigConflict.self) { try UVConfig.configure(path: path, index: index) }
        #expect(conflict.removesToken)
        try UVConfig.fix(path: path, index: index)
        #expect(try !String(contentsOf: path, encoding: .utf8).contains("glpat-"))
        #expect(try !UVConfig.configure(path: path, index: index))
    }

    @Test func aConflictWithoutATokenDoesNotSayItRemovesOne() throws {
        let path = try temporaryFile("preview = true\n[[index]]\nname = \"gitlab\"\nurl = \"\(index.absoluteString)\"\n")
        let conflict = try #require(throws: UVConfigConflict.self) { try UVConfig.configure(path: path, index: index) }
        #expect(!conflict.removesToken)
    }

    @Test(arguments: [
        "preview = true\n[[index]\nurl = \"x\"\n",
        "preview-features = \"native-auth\"\n",
    ])
    func leavesAFileItCantReadAlone(original: String) throws {
        let path = try temporaryFile(original)
        let error = try #require(throws: AppError.self) { try UVConfig.configure(path: path, index: index) }
        #expect(!error.isBug)
        #expect(try String(contentsOf: path, encoding: .utf8) == original)
    }

    @Test func readsPastStringsThatLookLikeSettings() throws {
        let scan = try TOMLScan("\u{FEFF}a = '''\n[[index]]\nurl = \"\(Self.plain)\"\n'''\nb = \"\"\"\nx\\\n  \"\"\"\"\nc = \"\\\"# [[index]]\"\n[[index]]\nurl = \"\\u0068ttps://x\"\n")
        #expect(scan.start == 3)
        #expect(scan.indexes.map(\.url) == ["https://x"])
    }

    @Test func leavesAFileThatIsntTextAlone() throws {
        let path = try temporaryFile()
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data([0xFF, 0xFE, 0x00, 0x41])
        try original.write(to: path)
        #expect(throws: AppError.self) { try UVConfig.configure(path: path, index: index) }
        #expect(try Data(contentsOf: path) == original)
    }

    @Test(.enabled(if: UV.find() != nil)) func uvChecksTheConfig() throws {
        let uv = try #require(UV.find())
        try uv.checkConfig(native + "\n" + entry)
        let error = try #require(throws: AppError.self) {
            try uv.checkConfig("[[index]]\nurl = \"\(Self.user)\"\nexplicit = true\n")
        }
        #expect(error.message.contains("requires a `name`"))
        #expect(!error.message.contains(FileManager.default.temporaryDirectory.path))
    }

    @Test func writesNothingValidationRejects() throws {
        let path = try temporaryFile("")
        #expect(throws: AppError.self) {
            try UVConfig.configure(path: path, index: index) { _ in throw AppError(message: "no") }
        }
        #expect(try String(contentsOf: path, encoding: .utf8) == "")
    }

    @Test func asksBeforeReplacingAnIndexForTheSameURL() throws {
        let original = native + "[[index]]\nname = \"gitlab\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple\"\n"
        let path = try temporaryFile(original)
        let conflict = try #require(throws: UVConfigConflict.self) { try UVConfig.configure(path: path, index: index) }
        #expect(conflict.diff == [
            DiffLine(.same, "preview-features = [\"native-auth\"]"),
            DiffLine(.same, "[[index]]"),
            DiffLine(.same, "name = \"gitlab\""),
            DiffLine(.same, "url = \"https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple\""),
            DiffLine(.added, "explicit = true"),
        ])
        #expect(try String(contentsOf: path, encoding: .utf8) == original)

        let proposed = try temporaryFile(conflict.after)
        try expectUVAccepts(proposed)
    }

    @Test func fixesTheEntryInPlace() throws {
        let other = "[[index]]\nname = \"other\"\nurl = \"https://example.com/simple\"\n"
        let conflicting = "[[index]]\nname = \"gitlab\"\nurl = \"https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple\"\nauthenticate = \"always\"\nexplicit = false\n"
        let path = try temporaryFile(native + "\n" + conflicting + "\n" + other)

        try UVConfig.fix(path: path, index: index)

        let fixed = conflicting
            .replacingOccurrences(of: "https://gitlab.com", with: "https://__token__@gitlab.com")
            .replacingOccurrences(of: "explicit = false", with: "explicit = true")
        #expect(try String(contentsOf: path, encoding: .utf8) == native + "\n" + fixed + "\n" + other)
        #expect(try !UVConfig.configure(path: path, index: index))
        try expectUVAccepts(path)
    }

    /// uv refuses an explicit index without a name, so the fix names it.
    @Test(arguments: ["", "explicit = true\n"])
    func namesAnUnnamedEntry(explicit: String) throws {
        let unnamed = "[[index]]\nurl = \"https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple\"\n" + explicit
        let path = try temporaryFile(native + unnamed)
        #expect(throws: UVConfigConflict.self) { try UVConfig.configure(path: path, index: index) }

        try UVConfig.fix(path: path, index: index)

        #expect(try String(contentsOf: path, encoding: .utf8) == native + "[[index]]\nname = \"uv-gitlab-auth\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/123/-/packages/pypi/simple\"\nexplicit = true\n")
        #expect(try !UVConfig.configure(path: path, index: index))
        try expectUVAccepts(path)
    }
}

@Suite struct BugReports {
    func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
    }

    @Test func fillsInTheIssue() {
        let message = "uv auth login failed: error: Failed to parse: /Users/robin/.config/uv/uv.toml\n  cause: a + b"
        let url = BugReport.url(message: message, app: "0.5.2 build 12", macOS: "Version 26.1", uv: "uv 0.13.5", home: "/Users/robin")
        let fields = query(url)

        #expect(url.absoluteString.hasPrefix("https://github.com/jvacek/uv-gitlab-auth/issues/new?"))
        #expect(fields["title"] == "uv auth login failed: error: Failed to parse: ~/.config/uv/uv.toml")
        #expect(fields["body"]!.contains("~/.config/uv/uv.toml\n  cause: a + b\n```"))
        #expect(fields["body"]!.contains("- uv GitLab Auth 0.5.2 build 12\n- macOS Version 26.1\n- uv 0.13.5"))
        #expect(!url.absoluteString.contains("robin"))
    }

    @Test(arguments: [
        (GitLabError.tokenRejected as Error, false),
        (GitLabError.notHTTPS("http://x"), false),
        (GitLabError.http(status: 503, body: ""), false),
        (GitLabError.http(status: 404, body: ""), true),
        (URLError(.notConnectedToInternet), false),
        (AppError(message: "Do this", isBug: false), false),
        (AppError(message: "uv auth login failed"), true),
        (CocoaError(.fileWriteNoPermission), true),
    ])
    func tellsBugsFromProblemsTheUserCanFix(error: Error, isBug: Bool) {
        #expect(BugReport.isBug(error) == isBug)
    }

    @Test func leavesTokensOut() {
        let oauth = String(repeating: "ab12", count: 16)
        let message = "rejected glpat-AbC_12-x.yz9 and gloas-0123456789abcdef, OAuth \(oauth), custom ACME-s3cr3t-tok3n, glossary-entry"
        let body = query(BugReport.url(message: message, app: "1", macOS: "1", uv: nil, secrets: ["ACME-s3cr3t-tok3n"]))["body"]!
        #expect(body.contains("rejected [token] and [token], OAuth [token], custom [token], glossary-entry"))
    }

    @Test func staysShortEnoughForGitHub() {
        let url = BugReport.url(message: String(repeating: "é", count: 20_000), app: "1", macOS: "1", uv: nil)
        #expect(url.absoluteString.count <= 8000)
        #expect(query(url)["body"]!.contains("éé…\n```"))
        #expect(query(url)["body"]!.contains("- uv not found"))
    }
}

@Suite struct IndexCheck {
    @Test func pinsThePackageToTheRegistry() throws {
        let project = UV.checkProject(index)
        #expect(project.contains("url = \"\(index.absoluteString)\"\nexplicit = true"))
        #expect(project.contains("uv-gitlab-auth-check = { index = \"uv-gitlab-auth-test\" }"))
        _ = try TOMLScan(project)
    }

    @Test func passesWhenThePackageIsMissing() throws {
        try UV.checkResult(status: 1, errors: "cause: Because uv-gitlab-auth-check was not found in the package registry and you require it")
    }

    @Test func passesWhenThePackageExists() throws {
        try UV.checkResult(status: 0, errors: "")
    }

    @Test(arguments: [
        "cause: Because uv-gitlab-auth-check was not found in the package registry\nhint: An index URL (https://gitlab.com/...) could not be queried due to a lack of valid authentication credentials (401 Unauthorized)",
        "error: Failed to fetch: `https://gitlab.com/...` HTTP status client error (403 Forbidden)",
        "error: Missing credentials for https://gitlab.com/...",
        "error: Failed to fetch: connection refused",
    ])
    func failsOtherwise(errors: String) {
        #expect(throws: AppError.self) { try UV.checkResult(status: 2, errors: errors) }
    }
}

@Suite struct UVVersion {
    @Test func readsTheNumber() {
        #expect(UV.versionNumber("uv 0.13.5 (46776a95d 2026-10-21 aarch64-apple-darwin)") == [0, 13, 5])
        #expect(UV.versionNumber("uv 0.11.22") == [0, 11, 22])
        #expect(UV.versionNumber("uv 0.12.0-rc1 (abc)") == [0, 12, 0])
        #expect(UV.versionNumber("something else") == nil)
    }

    @Test func comparesToTheMinimum() throws {
        let old = try #require(UV.versionNumber("uv 0.11.21"))
        let new = try #require(UV.versionNumber("uv 0.11.22"))
        #expect(old.lexicographicallyPrecedes(UV.minimumVersion))
        #expect(!new.lexicographicallyPrecedes(UV.minimumVersion))
        #expect(![0, 12, 0].lexicographicallyPrecedes(UV.minimumVersion))
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["GITLAB_TOKEN"] != nil))
struct LiveGitLab {
    @Test func findsTheRegistries() async throws {
        let token = ProcessInfo.processInfo.environment["GITLAB_TOKEN"]!
        let registries = try await GitLab(server: URL(string: "https://gitlab.com")!).registries(token)
        print(registries.map { "\($0.group) \($0.indexURL)" })
        #expect(!registries.isEmpty)
    }
}
