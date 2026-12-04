import AppKit
import Core
import SwiftUI

/// How the token in the keychain looks right now.
enum TokenState: Equatable {
    case loading
    case ok(expiresAt: Date?)
    /// A renewal rotated the token but couldn't write it to the keychain; it waits in the rescue file.
    case rescued
    /// GitLab answered 401: the token was revoked, expired or renewed elsewhere.
    case rejected
    /// No answer from GitLab, so nothing is known about the token.
    case unreachable(String)
    /// Anything else, which the app didn't expect.
    case failed(String)
    case noUV

    var isOK: Bool {
        if case .ok = self { true } else { false }
    }
}

/// The one-line verdict the status screen leads with, and the button that fixes it.
struct Health: Equatable {
    enum Tone { case good, warning, bad }
    enum Fix { case newToken, saveRescued, approveLoginItem, turnOnRenewal, restartRenewal, showInFinder, installUV, retry }

    var tone: Tone
    var title: String
    var detail: String
    var fix: Fix?
}

struct Notice: Equatable {
    var text: String
    var isError = false
    /// Offers Report Bug…, for an error the user can't fix themselves.
    var isBug = false

    static func error(_ error: Error) -> Notice {
        Notice(text: error.localizedDescription, isError: true, isBug: BugReport.isBug(error))
    }
}

@MainActor
final class Model: ObservableObject {
    /// The registry already set up, or nil before the first setup.
    @Published private(set) var index = Settings.indexURL
    @Published private(set) var token = TokenState.loading
    /// The token in the keychain, read again on every refresh because renewal replaces it.
    @Published private(set) var savedToken: String?
    @Published private(set) var agent = Agent.State.off
    @Published private(set) var lastCheck = Settings.lastCheck
    /// What the app is doing right now, shown next to the spinner. Nil when idle.
    @Published private(set) var step: String?
    @Published var notice: Notice?

    var busy: Bool { step != nil }
    /// Whether this copy of the app may install the renewal job, which only one in an Applications
    /// folder may. See `Agent.mayInstall`.
    let mayInstallAgent: Bool

    var registryName: String { Settings.registryName ?? index?.host() ?? "" }

    init() {
        agent = Agent.State.current
        mayInstallAgent = Agent.mayInstall
    }

    /// A model with fixed state, for previews.
    init(index: URL?, token: TokenState, agent: Agent.State = .running, lastCheck: Date? = Date(),
         mayInstallAgent: Bool = true, notice: Notice? = nil, step: String? = nil) {
        self.index = index
        self.step = step
        self.mayInstallAgent = mayInstallAgent
        self.token = token
        self.agent = agent
        self.lastCheck = lastCheck
        self.notice = notice
    }

    /// The job runs at every login and every day, so a check this old means launchd isn't running it.
    static let staleAfterDays = 2

    private var lastCheckIsStale: Bool {
        guard let lastCheck else { return false }
        return Day.between(lastCheck, Day.today()) > Self.staleAfterDays
    }

    var health: Health? {
        switch token {
        case .loading:
            return nil
        case .noUV:
            return Health(tone: .bad, title: "uv isn't installed", detail: "Install uv, then open this window again.", fix: .installUV)
        case .rejected:
            return Health(tone: .bad, title: "uv can't sign in to GitLab",
                          detail: GitLabError.tokenRejected.localizedDescription, fix: .newToken)
        case .unreachable(let reason):
            return Health(tone: .warning, title: "Can't reach GitLab", detail: reason, fix: .retry)
        case .failed(let reason):
            return Health(tone: .bad, title: "uv can't sign in to GitLab", detail: reason, fix: .newToken)
        case .rescued:
            return Health(tone: .warning, title: "Renewed token not saved",
                          detail: "The keychain refused it. It's kept on disk until you save it.", fix: .saveRescued)
        case .ok(let expiresAt):
            // Every fix below installs the job, which this copy may not do. A job another copy
            // installed and that works is fine, though.
            if !mayInstallAgent, agent != .running || lastCheckIsStale {
                return Health(tone: .warning, title: "Move the app to Applications",
                              detail: "Renewal only runs from there.", fix: .showInFinder)
            }
            switch agent {
            case .running where lastCheckIsStale:
                return Health(tone: .warning, title: "Renewal hasn't run since \(lastCheck!.formatted(date: .abbreviated, time: .omitted))",
                              detail: "macOS stopped starting it.", fix: .restartRenewal)
            case .cantStart:
                return Health(tone: .warning, title: "macOS won't start renewal", detail: "The token won't renew.", fix: .restartRenewal)
            case .running:
                return Health(tone: .good, title: "uv is signed in to GitLab",
                              detail: expiresAt.map { "Renews itself on \(Day.format(Renewer.renewsFrom($0))), even after you quit this app." }
                                  ?? "The token never expires.")
            case .disabled:
                return Health(tone: .warning, title: "Renewal is off in Login Items",
                              detail: "Turn it back on, or the token won't renew.", fix: .approveLoginItem)
            case .notLoaded:
                return Health(tone: .warning, title: "Renewal isn't loaded", detail: "The token won't renew.", fix: .restartRenewal)
            case .off:
                return Health(tone: .warning, title: "Renewal is off", detail: "The token won't renew.", fix: .turnOnRenewal)
            }
        }
    }

    func refresh() async {
        await refreshAgent()
        lastCheck = Settings.lastCheck
        guard let url = index else { return }
        guard let uv = UV.find() else {
            token = .noUV
            return
        }
        if FileManager.default.fileExists(atPath: Settings.rescueFile.path) {
            token = .rescued
            return
        }
        do {
            let gitlab = try GitLab(indexURL: url)
            let secret = try await Task.detached { try uv.readToken(index: url) }.value
            savedToken = secret
            let info = try await gitlab.tokenInfo(secret)
            token = .ok(expiresAt: info.expiresAt)
            // Setups saved before the name was kept only have the URL; look the group up once.
            if Settings.registryName == nil,
               let match = try? await gitlab.registries(secret).first(where: { $0.indexURL == url.withoutUserInfo }) {
                Settings.registryName = match.group
                objectWillChange.send()
            }
        } catch GitLabError.tokenRejected {
            token = .rejected
        } catch let error as URLError {
            token = .unreachable(error.localizedDescription)
        } catch GitLabError.http(let status, let body) where status >= 500 {
            token = .unreachable(GitLabError.http(status: status, body: body).localizedDescription)
        } catch {
            token = .failed(error.localizedDescription)
        }
    }

    /// Reads where renewal stands, after quietly fixing a job that isn't loaded or points at an
    /// old copy of the app.
    func refreshAgent() async {
        // This runs every time the app comes to the front, and each install starts a renewal run,
        // so it installs at most once per launch. A job that stays broken waits for Restart renewal.
        // The flag is set before the await because opening the window and the app becoming active
        // both land here at launch, and a second bootstrap at the same time fails.
        if index != nil, !repaired {
            repaired = true
            repaired = await Agent.repairIfNeeded()
        }
        agent = Agent.State.current
    }

    private var repaired = false

    /// Stores the token for the registry, adds what uv needs to uv.toml and turns on renewal.
    /// Throws `UVConfigConflict` when uv.toml already lists the registry in a way that needs changing.
    func save(token: String, index url: URL, registryName: String) async throws {
        step = "Checking the token…"
        defer { step = nil }
        let info = try await GitLab(indexURL: url).tokenInfo(token)
        if let missing = Self.missingScopes(info) { throw AppError(message: missing, isBug: false) }
        try await store(index: url, registryName: registryName) { token }
    }

    /// Like `save(token:)`, with a token created with the OAuth token from signing in. The OAuth
    /// token is revoked when this ends, unless uv.toml needs a look first: Update uv.toml uses it again.
    func save(signedIn oauth: String, app: OAuthApp, index url: URL, registryName: String) async throws {
        step = "Checking the token…"
        defer { step = nil }
        let gitlab = try GitLab(indexURL: url)
        // The token this one replaces, so it doesn't stay valid until it expires. Only one for the
        // same server; a token that no longer works has nothing left to revoke.
        var replaced: Int?
        if let index, let old = savedToken, (try? GitLab(indexURL: index))?.api == gitlab.api {
            replaced = try? await gitlab.tokenInfo(old).id
        }
        var created: NewToken?
        do {
            try await store(index: url, registryName: registryName) {
                step = "Creating a token…"
                let new = try await gitlab.createToken(
                    oauth, description: Self.tokenDescription,
                    expiresAt: Day.adding(Renewer.newLifetimeDays, to: Day.today())
                )
                created = new
                return new.token
            }
        } catch let conflict as UVConfigConflict {
            throw conflict
        } catch {
            // A token uv never got would stay valid, unused, for months.
            if let id = created?.id {
                do { try await gitlab.revokeToken(id: id, with: oauth) } catch { log.error("Couldn't revoke the unsaved token: \(error.localizedDescription, privacy: .public)") }
            }
            await Self.revoke(oauth, app)
            throw error
        }
        step = "Revoking the old token…"
        do {
            if let replaced { try await gitlab.revokeToken(id: replaced, with: oauth) }
        } catch {
            log.error("Couldn't revoke the replaced token: \(error.localizedDescription, privacy: .public)")
        }
        await Self.revoke(oauth, app)
    }

    /// Ends the sign-in's access now instead of after its two hours.
    static func revoke(_ oauth: String, _ app: OAuthApp) async {
        do { try await app.revoke(oauth) } catch { log.error("Couldn't revoke the OAuth token: \(error.localizedDescription, privacy: .public)") }
    }

    /// One token per Mac, so the description says which Mac this one is for.
    static var tokenDescription: String {
        let mac = Host.current().localizedName ?? "a Mac"
        return "uv access to the private package registry from \(mac). Renewed automatically by uv GitLab Auth."
    }

    /// `token` runs once uv.toml is in order, so a uv.toml that needs a look first doesn't cost a new token.
    private func store(index url: URL, registryName: String, token: () async throws -> String) async throws {
        let uv = try UV.locate()
        try await updateConfig { try UVConfig.configure(path: UVConfig.defaultPath, index: url, validate: uv.checkConfig) }
        do {
            // Released before the renewal job is loaded below, which starts a run of its own.
            let lock = try await Self.renewalLock()
            defer { lock.release() }
            let secret = try await token()
            step = "Saving the token to the keychain…"
            // uv runs off the main thread, so the window keeps drawing while it works.
            try await Task.detached { try uv.storeToken(secret, index: url) }.value
        }
        Settings.indexURL = url
        Settings.registryName = registryName
        index = url
        try? FileManager.default.removeItem(at: Settings.rescueFile)
        // The token is saved by now. Renewal turned off in Login Items stays off, and a job launchd
        // won't load shows in the header with its fix, so neither fails the save.
        // A copy outside Applications may not install it, and the header says so.
        if mayInstallAgent, Agent.State.current != .disabled {
            step = "Turning on renewal…"
            do { try await Agent.install() } catch { notice = .error(error) }
        }
        agent = Agent.State.current
        if await Notifier.willAsk() { step = "Waiting for notification permission…" }
        if await Notifier.requestPermission() {
            await Notifier.post("This is where you'll hear about it if your GitLab token can't be renewed.")
        }
        step = "Checking the setup…"
        await refresh()
    }

    /// A background run holds the lock for a few seconds, so wait for it instead of failing the setup.
    private static func renewalLock() async throws -> RenewalLock {
        for _ in 0..<20 {
            if let lock = try? RenewalLock(beside: Settings.rescueFile) { return lock }
            try await Task.sleep(for: .milliseconds(500))
        }
        return try RenewalLock(beside: Settings.rescueFile)
    }

    /// Edits uv.toml where `edit` says, with uv checking the result off the main thread.
    func updateConfig(_ edit: @escaping @Sendable () throws -> Void) async throws {
        let previous = step
        step = "Updating uv.toml…"
        defer { step = previous }
        try await Task.detached(operation: edit).value
    }

    func saveRescued() async {
        guard let index, let rescued = try? String(contentsOf: Settings.rescueFile, encoding: .utf8) else { return }
        notice = nil
        do {
            try await save(token: rescued, index: index, registryName: registryName)
            notice = notice ?? Notice(text: "Saved.")
        } catch {
            notice = .error(error)
        }
    }

    /// Installs the job again. It runs when loaded, so a working job records a check within seconds.
    func restartRenewal() async {
        step = "Restarting renewal…"
        defer { step = nil }
        let before = Settings.lastCheck
        do {
            try await Agent.install()
        } catch {
            notice = .error(error)
            await refresh()
            return
        }
        await waitForCheck(since: before)
    }

    /// The background job records a check within seconds of starting. Waits for that, then shows
    /// what happened.
    private func waitForCheck(since before: Date?) async {
        step = "Waiting for renewal to run…"
        for _ in 0..<15 where Settings.lastCheck == before {
            try? await Task.sleep(for: .seconds(1))
        }
        notice = Settings.lastCheck == before ? Notice(text: "Renewal didn't run.", isError: true, isBug: true) : nil
        await refresh()
    }

    func renewNow() async {
        guard let url = index else { return }
        step = "Renewing…"
        defer { step = nil }
        do {
            if case .renewed(let expiresAt) = try await Renewer(index: url).run(today: Day.today(), force: true) {
                log.info("Renewed the token by hand, it now expires \(Day.format(expiresAt), privacy: .public)")
                notice = Notice(text: "Renewed. Expires on \(Day.format(expiresAt)).")
            }
        } catch {
            notice = .error(error)
        }
        await refresh()
    }

    func testUV() async {
        guard let url = index else { return }
        step = "Testing uv…"
        defer { step = nil }
        notice = nil
        do {
            let uv = try UV.locate()
            try await Task.detached { try uv.checkIndex(url) }.value
            notice = Notice(text: "uv reached the registry.")
        } catch {
            notice = .error(error)
        }
    }

    static func missingScopes(_ info: TokenInfo) -> String? {
        guard !info.missingScopes.isEmpty else { return nil }
        return "This token is missing \(info.missingScopes.joined(separator: ", ")). Create a new one."
    }

    static func extraScopes(_ info: TokenInfo) -> String? {
        guard !info.extraScopes.isEmpty else { return nil }
        return "This token also has \(info.extraScopes.joined(separator: ", ")), which uv doesn't need, "
            + "and renewal keeps it valid for good. A new token with only read_api and self_rotate is safer."
    }
}
