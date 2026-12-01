import Foundation

/// Where the token is kept: uv's own credential store.
public protocol CredentialStore: Sendable {
    func readToken(index: URL) throws -> String
    func storeToken(_ token: String, index: URL) throws
}

public struct UVError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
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

    public init(executable: URL) {
        self.executable = executable
    }

    public func readToken(index: URL) throws -> String {
        try auth(["token", "--username", Self.username, index.withoutUserInfo.absoluteString])
    }

    public func storeToken(_ token: String, index: URL) throws {
        _ = try auth(["login", index.withoutUserInfo.absoluteString, "--token", "-"], stdin: token)
    }

    private func auth(_ args: [String], stdin: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["auth"] + args
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["UV_PREVIEW_FEATURES": UVConfig.nativeAuth]
        ) { $1 }
        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input
        try process.run()
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw UVError(message: "uv auth \(args[0]) failed: \(detail)")
        }
        return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
