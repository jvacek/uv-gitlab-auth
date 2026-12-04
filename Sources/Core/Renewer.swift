import Foundation

public enum RenewalOutcome: Equatable, Sendable {
    case notDue(expiresAt: Date?)
    case renewed(expiresAt: Date)
}

public struct RenewalInProgress: Error, LocalizedError {
    public var errorDescription: String? { "Another renewal is running. Try again in a minute." }
}

/// Held by whoever replaces the token in the keychain: a renewal for its whole run, and setup
/// while it saves a new token. Rotating a token another run already rotated makes GitLab revoke
/// every token in its family, and a renewal that overlaps a setup would save over the new token.
public struct RenewalLock: Sendable {
    private let descriptor: Int32

    static func file(beside rescueFile: URL) -> URL {
        rescueFile.deletingLastPathComponent().appending(path: "renew.lock")
    }

    /// Throws `RenewalInProgress` when someone else holds it.
    public init(beside rescueFile: URL) throws {
        let file = Self.file(beside: rescueFile)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        descriptor = open(file.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw RenewalInProgress()
        }
    }

    public func release() {
        close(descriptor)
    }
}

public struct Renewer: Sendable {
    public static let renewWhenDaysLeft = 60
    public static let newLifetimeDays = 180

    let api: any TokenAPI
    let store: any CredentialStore
    let index: URL
    /// Where a renewed token goes if the keychain write fails, so it isn't lost.
    let rescueFile: URL

    public init(api: any TokenAPI, store: any CredentialStore, index: URL, rescueFile: URL) {
        self.api = api
        self.store = store
        self.index = index
        self.rescueFile = rescueFile
    }

    public static func renewsFrom(_ expiresAt: Date) -> Date {
        Day.adding(-renewWhenDaysLeft, to: expiresAt)
    }

    public static func isDue(_ info: TokenInfo, today: Date) -> Bool {
        guard let expiresAt = info.expiresAt else { return false }
        return today >= renewsFrom(expiresAt)
    }

    var lockFile: URL { RenewalLock.file(beside: rescueFile) }

    public func run(today: Date, force: Bool = false) async throws -> RenewalOutcome {
        let lock = try RenewalLock(beside: rescueFile)
        defer { lock.release() }

        let token = try store.readToken(index: index)
        let info = try await api.tokenInfo(token)
        guard force || Self.isDue(info, today: today) else {
            return .notDue(expiresAt: info.expiresAt)
        }

        let new: NewToken
        do {
            new = try await api.rotate(token, expiresAt: Day.adding(Self.newLifetimeDays, to: today))
        } catch let error as URLError {
            // GitLab may have rotated the token before the connection dropped, which revokes the old
            // one. That's no quiet offline run: the user has to hear about it now.
            throw AppError(message: "The connection dropped while renewing the token (\(error.localizedDescription)). If uv can't sign in anymore, create a new token.", isBug: false)
        }
        do {
            try store.storeToken(new.token, index: index)
        } catch {
            // GitLab already revoked the old token, so losing this one would lock the user out.
            guard Self.writePrivately(new.token, to: rescueFile) else {
                throw AppError(message: "\(error.localizedDescription) The renewed token couldn't be saved anywhere, so create a new one on GitLab.")
            }
            throw error
        }
        return .renewed(expiresAt: new.expiresAt)
    }

    /// Creates the file readable only by the user from the start, so the token is never open to
    /// others, not even for a moment.
    static func writePrivately(_ text: String, to url: URL) -> Bool {
        guard (try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil else { return false }
        let file = open(url.path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        // open leaves the mode of a file that already exists as it was.
        guard fchmod(file, 0o600) == 0 else { return false }
        let data = Data(text.utf8)
        return data.withUnsafeBytes { write(file, $0.baseAddress, $0.count) } == data.count
    }
}
