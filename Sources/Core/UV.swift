import Foundation

/// Where the token is kept: uv's own credential store.
public protocol CredentialStore: Sendable {
    func readToken(index: URL) throws -> String
    func storeToken(_ token: String, index: URL) throws
}

/// uv, run with its keychain store turned on so it never falls back to its plaintext file.
public struct UV: CredentialStore {
    public static let username = "__token__"
    public let executable: URL

    /// Apps don't get the shell's PATH, so look where the uv installers put it.
    public static func find(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> UV? {
        let candidates = [
            home.appending(path: ".local/bin/uv"),
            home.appending(path: ".cargo/bin/uv"),
            URL(filePath: "/opt/homebrew/bin/uv"),
            URL(filePath: "/usr/local/bin/uv"),
        ]
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            .map(UV.init(executable:))
    }

    /// `find`, for callers that can't go on without uv.
    public static func locate() throws -> UV {
        guard let uv = find() else {
            throw AppError(message: "uv isn't installed. Install it from docs.astral.sh/uv, then try again.", isBug: false)
        }
        return uv
    }

    public init(executable: URL) {
        self.executable = executable
    }

    public func readToken(index: URL) throws -> String {
        try auth(["token", "--username", Self.username, index.withoutUserInfo.absoluteString])
    }

    public func storeToken(_ token: String, index: URL) throws {
        _ = try auth(["login", index.withoutUserInfo.absoluteString, "--token", "-"], stdin: token)
    }

    /// A package name no registry should have, so the lookup ends with "not found" instead of a download.
    static let checkPackage = "uv-gitlab-auth-check"

    /// Asks uv for a package from the registry the way a project would: the bare index URL, the
    /// user's uv.toml, and the keychain. A 401 or 403 means uv didn't find or send the token.
    public func checkIndex(_ index: URL) throws {
        // A folder of its own, so no other project's settings get in the way.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.checkProject(index).write(to: folder.appending(path: "pyproject.toml"), atomically: true, encoding: .utf8)
        // --no-build: whatever the registry answers with, nothing of it runs.
        let result = try run(
            ["pip", "compile", "pyproject.toml", "--no-build", "--no-deps", "--no-cache", "--python-version", "3.12", "--quiet"],
            in: folder
        )
        try Self.checkResult(status: result.status, errors: result.errors)
    }

    /// A project that pins the check package to the registry, the way a real project pins its own
    /// packages. uv then asks this registry alone, never another index in the user's uv.toml.
    static func checkProject(_ index: URL) -> String {
        """
        [project]
        name = "uv-gitlab-auth-test"
        version = "0"
        requires-python = ">=3.12"
        dependencies = ["\(checkPackage)"]

        [[tool.uv.index]]
        name = "uv-gitlab-auth-test"
        url = \(UVConfig.quoted(index.withoutUserInfo.absoluteString))
        explicit = true

        [tool.uv.sources]
        \(checkPackage) = { index = "uv-gitlab-auth-test" }

        """
    }

    static func checkResult(status: Int32, errors: String) throws {
        if status == 0 { return }  // someone published the name; GitLab still let uv in
        if errors.contains("401") || errors.contains("403") || errors.contains("credentials") {
            throw AppError(message: "uv couldn't log in to the registry. Click Save to store the token again.\n\(errors)")
        }
        guard errors.contains("not found in the package registry") else {
            throw AppError(message: "uv couldn't reach the registry.\n\(errors)")
        }
    }

    /// Throws when uv wouldn't accept the text as its config, so the app never writes a uv.toml
    /// that stops uv working.
    public func checkConfig(_ text: String) throws {
        if let version = version(), let number = Self.versionNumber(version), number.lexicographicallyPrecedes(Self.minimumVersion) {
            throw AppError(
                message: "uv \(number.map(String.init).joined(separator: ".")) is too old to read preview-features from uv.toml. "
                    + "Update it to \(Self.minimumVersion.map(String.init).joined(separator: ".")) or newer "
                    + "(uv self update, or brew upgrade uv), then try again.",
                isBug: false
            )
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "uv.toml")
        try text.write(to: file, atomically: true, encoding: .utf8)
        // Reads the config and nothing else: no Python, no network.
        let result = try run(["--config-file", file.path, "--offline", "tool", "dir"], in: folder)
        guard result.status == 0 else {
            throw AppError(message: "uv wouldn't accept the change to uv.toml, so it was left as it is.\n"
                + result.errors.replacingOccurrences(of: file.path, with: "uv.toml"))
        }
    }

    /// Such as "uv 0.13.5 (46776a95d 2026-10-21 aarch64-apple-darwin)".
    public func version() -> String? {
        guard let result = try? run(["--version"]), result.status == 0 else { return nil }
        return result.output
    }

    /// The first uv that accepts `preview-features` in uv.toml.
    static let minimumVersion = [0, 11, 22]

    /// [0, 13, 5] from "uv 0.13.5 (...)"; nil when the output isn't in that shape.
    static func versionNumber(_ version: String) -> [Int]? {
        let words = version.split(separator: " ")
        guard words.count >= 2, words[0] == "uv" else { return nil }
        let parts = words[1].split(separator: ".").map { Int($0.prefix { $0.isNumber }) }
        guard parts.count >= 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    private func auth(_ args: [String], stdin: String? = nil) throws -> String {
        let result = try run(["auth"] + args, stdin: stdin, environment: ["UV_PREVIEW_FEATURES": UVConfig.nativeAuth])
        guard result.status == 0 else {
            throw AppError(message: "uv auth \(args[0]) failed: \(result.errors)")
        }
        return result.output
    }

    /// Long enough for a slow registry with uv's retries, short enough that the background run,
    /// which can't quit while it waits for uv, still ends.
    static let timeout: TimeInterval = 120

    private func run(
        _ args: [String], stdin: String? = nil, in folder: URL? = nil, environment: [String: String] = [:]
    ) throws -> (status: Int32, output: String, errors: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        try process.run()

        let timedOut = Flag()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout, execute: watchdog)
        defer { watchdog.cancel() }

        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try input.fileHandleForWriting.close()
        // Both pipes at once: uv stops when the one nobody reads fills up.
        let err = Collected()
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) { err.data = errors.fileHandleForReading.readDataToEndOfFile() }
        let out = output.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        if timedOut.isSet {
            throw AppError(message: "uv \(args.first ?? "") didn't finish within \(Int(Self.timeout)) seconds, so it was stopped.", isBug: false)
        }
        func text(_ data: Data) -> String {
            String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (process.terminationStatus, text(out), text(err.data))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// Written by the reading thread before `DispatchGroup.wait` returns, read only after.
    private final class Collected: @unchecked Sendable {
        var data = Data()
    }
}
