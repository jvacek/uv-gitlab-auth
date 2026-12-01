import Foundation

public enum RenewalOutcome: Equatable, Sendable {
    case notDue(expiresAt: Date?)
    case renewed(expiresAt: Date)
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

    public static func renewsFrom(_ info: TokenInfo) -> Date? {
        info.expiresAt.map { Day.adding(-renewWhenDaysLeft, to: $0) }
    }

    public static func isDue(_ info: TokenInfo, today: Date) -> Bool {
        guard let expiresAt = info.expiresAt else { return false }
        return Day.between(today, expiresAt) <= renewWhenDaysLeft
    }

    public func run(today: Date, force: Bool = false) async throws -> RenewalOutcome {
        let token = try store.readToken(index: index)
        let info = try await api.tokenInfo(token)
        guard force || Self.isDue(info, today: today) else {
            return .notDue(expiresAt: info.expiresAt)
        }

        let new = try await api.rotate(token, expiresAt: Day.adding(Self.newLifetimeDays, to: today))
        do {
            try store.storeToken(new.token, index: index)
        } catch {
            // GitLab already revoked the old token, so losing this one would lock the user out.
            try FileManager.default.createDirectory(at: rescueFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: rescueFile.path, contents: Data(new.token.utf8), attributes: [.posixPermissions: 0o600])
            throw error
        }
        return .renewed(expiresAt: new.expiresAt)
    }
}
