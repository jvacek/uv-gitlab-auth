import AppKit
import Core
import ServiceManagement
import SwiftUI

let windowSize = CGSize(width: 420, height: 440)

enum Lookup: Equatable {
    case idle
    case searching
    case failed(String, isBug: Bool)
}

/// The app's one window: what's set up and whether it works, and the fields to set it up or change it.
public struct RootView: View {
    @StateObject private var model: Model
    /// Off in previews, which must not touch the network, launchd or the keychain.
    private let live: Bool

    /// gitlab.com, where the user signs in, or a self-hosted server, where they paste a token.
    @State private var hosted: Bool
    @State private var server: String
    /// The server as it was when the user last pressed Return or left the field. Lookups go there,
    /// so a token never goes to an address that's only half typed.
    @State private var committedServer: String
    @FocusState private var serverFocused: Bool
    /// A newly pasted token. Empty means keep the one in the keychain.
    @State private var token = ""
    /// The account signed in to just now, whose OAuth token creates the token on Save.
    @State private var signedIn: SignedIn?
    @State private var lookup = Lookup.idle
    /// The token in use can do more than uv needs.
    @State private var scopeWarning: String?
    @State private var registries: [Registry] = []
    @State private var selected: Registry?
    @State private var conflict: UVConfigConflict?
    /// The server and token the registries were found for, so the lookup doesn't run again for them.
    @State private var checked = ""
    @State private var showProject = false
    @State private var showScopes = false

    public init() {
        _model = StateObject(wrappedValue: Model())
        let saved = Settings.indexURL.flatMap { try? GitLab(indexURL: $0).server }
        _hosted = State(initialValue: saved == nil || saved == Self.gitLabCom)
        _server = State(initialValue: saved ?? "")
        _committedServer = State(initialValue: saved ?? "")
        live = true
    }

    /// Fixed state with registries already found, for previews.
    init(model: Model, registries: [Registry] = [], hosted: Bool = true, signedIn: String? = nil) {
        _model = StateObject(wrappedValue: model)
        _hosted = State(initialValue: hosted)
        _server = State(initialValue: hosted ? "" : "https://gitlab.example.com")
        _committedServer = State(initialValue: hosted ? "" : "https://gitlab.example.com")
        _signedIn = State(initialValue: signedIn.map { SignedIn(token: "", username: $0) })
        _registries = State(initialValue: registries)
        _selected = State(initialValue: registries.first { $0.indexURL == model.index } ?? registries.first)
        _checked = State(initialValue: "https://gitlab.com\n")
        live = false
    }

    private static let gitLabCom = OAuthApp.gitLabCom.server.absoluteString

    /// A token from this session: the OAuth token on gitlab.com, the pasted one on a server.
    private var newToken: String? {
        if hosted { return signedIn?.token }
        let pasted = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return pasted.isEmpty ? nil : pasted
    }

    private var tokenInUse: String? {
        if let newToken { return newToken }
        // The saved token belongs to the saved server. Never send it to another one.
        guard let index = model.index, let saved = try? GitLab(indexURL: index), saved.api == gitlab?.api else { return nil }
        return model.savedToken
    }

    /// The server tokens are sent to: gitlab.com, or the self-hosted one the user confirmed.
    private var gitlab: GitLab? { Self.gitlab(at: hosted ? Self.gitLabCom : committedServer) }

    /// The server as typed so far. Only for what sends no token: Create… and checking the address.
    private var typedGitLab: GitLab? { Self.gitlab(at: hosted ? Self.gitLabCom : typedServer) }

    private var typedServer: String { server.trimmingCharacters(in: .whitespaces) }

    /// The server field has an address that Return hasn't confirmed yet.
    private var serverPending: Bool { !hosted && typedServer != committedServer }

    private static func gitlab(at text: String) -> GitLab? {
        let url = URL(string: text.contains("://") ? text : "https://\(text)")
        guard let url, url.host() != nil else { return nil }
        return try? GitLab(server: url)
    }

    private var saveTitle: String {
        if conflict != nil { return "Update uv.toml" }
        return model.index == nil || newToken != nil ? "Set up uv" : "Save"
    }

    private var hasChanges: Bool {
        newToken != nil || (selected != nil && selected?.indexURL != model.index?.withoutUserInfo)
    }

    public var body: some View {
        Form {
            Section { header }

            Section {
                Picker("GitLab", selection: $hosted) {
                    Text("GitLab.com").tag(true)
                    Text("Self-hosted").tag(false)
                }
                .pickerStyle(.segmented)
                if hosted {
                    LabeledContent("Account") {
                        HStack {
                            Text(account).foregroundStyle(.secondary)
                            Button(signedIn == nil && tokenInUse == nil ? "Sign in…" : "Switch…") { signIn() }
                        }
                    }
                } else {
                    TextField("Server", text: $server, prompt: Text("https://gitlab.example.com"))
                        .focused($serverFocused)
                        .onSubmit { committedServer = typedServer }
                        .onChange(of: serverFocused) { focused in
                            if !focused { committedServer = typedServer }
                        }
                    LabeledContent("Token") {
                        HStack {
                            SecureField("Token", text: $token, prompt: Text(tokenInUse == nil ? "glpat-…" : "Saved"))
                                .labelsHidden()
                                .frame(minWidth: 200)
                            Button("Create…") { createToken() }
                                .disabled(typedGitLab == nil)
                            Button { showScopes.toggle() } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.borderless)
                                .help("What the token needs")
                                .popover(isPresented: $showScopes, arrowEdge: .bottom) { scopesHelp }
                        }
                    }
                }
                if let scopeWarning {
                    Label(scopeWarning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .failed(let reason, let isBug) = lookup {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(reason, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                        if isBug { ReportBugButton(message: reason) }
                    }
                }
                if lookup == .searching {
                    LabeledContent("Registry") {
                        HStack { ProgressView().controlSize(.small); Text("Checking…") }
                    }
                } else if lookup == .idle, !registries.isEmpty {
                    Picker("Registry", selection: $selected) {
                        ForEach(registries, id: \.self) { Text($0.group).tag(Optional($0)) }
                    }
                } else if model.index != nil {
                    LabeledContent("Registry", value: model.registryName)
                }
                if case .ok(let expiresAt) = model.token {
                    LabeledContent("Expires", value: expiresAt.map(Day.format) ?? "Never")
                    LabeledContent("Last check") { lastCheck }
                }
            } footer: {
                if typedGitLab == nil {
                    if !typedServer.isEmpty {
                        Footnote("Enter an https address.", color: .red)
                    }
                } else if serverPending {
                    Footnote("Press Return to check this server. Your token isn't sent anywhere until you do.")
                } else if model.index == nil {
                    // Setting up isn't the same as a project using the registry, which people expect.
                    Footnote((hosted ? "" : "Any token expiry works. ")
                        + "Set up uv gives uv the token and adds the registry to uv.toml. Each project still has to list the registry to use it.")
                }
            }

            if let conflict {
                Section {
                    if conflict.removesToken {
                        Label("uv.toml holds a token in plain text. Update uv.toml takes it out, and uv reads it from the keychain instead.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    DiffView(lines: conflict.diff)
                } header: {
                    Text("Changes to \(conflict.path.path)")
                }
            }

            if let index = model.index {
                Section { project(index) }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ActionBar(notice: model.notice, step: model.step) {
                if model.index != nil {
                    Button("Test uv") { Task { await model.testUV() } }
                    Button("Renew now") { Task { await model.renewNow() } }
                        .disabled(!model.token.isOK)
                }
                Spacer()
                Button(saveTitle) { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges || selected == nil || lookup != .idle || serverPending)
            }
            .disabled(model.busy)
        }
        .frame(width: windowSize.width, height: windowSize.height)
        .task {
            guard live else { return }
            await model.refresh()
        }
        .task(id: lookupKey) { if live { await findRegistries() } }
        // The diff is for one registry; Update uv.toml must not apply a fix nobody saw.
        .onChange(of: selected) { _ in conflict = nil }
        // Login Items changes happen in System Settings; catch up on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if live { Task { await model.refreshAgent() } }
        }
    }

    // MARK: Parts

    @ViewBuilder private var header: some View {
        // Signed in but no token yet. Without this, Switch… keeps showing the old setup's green check.
        if hosted, signedIn != nil {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.busy || lookup == .searching ? "Finishing setup…" : "One step left").font(.headline)
                    Text(conflict != nil
                         ? "Check the changes to uv.toml below, then click Update uv.toml. uv isn't set up until you do."
                         : "Pick the registry uv should use, then click Set up uv. uv isn't set up until you do.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        } else if model.index == nil {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep uv signed in to GitLab").font(.headline)
                    Text("GitLab tokens expire, and uv sync stops working when they do. This app keeps your token in the keychain and replaces it before it runs out.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if let health = model.health {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: health.tone.symbol)
                    .font(.title)
                    .foregroundStyle(health.tone.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(health.title).font(.headline)
                    if !health.detail.isEmpty {
                        Text(health.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 12) {
                        if let fix = health.fix {
                            Button(fix.title) { perform(fix) }
                                .buttonStyle(.borderedProminent)
                        }
                        // Only an error the app didn't expect. A rejected token or a dropped connection isn't a bug.
                        if case .failed(let reason) = model.token { ReportBugButton(message: reason) }
                    }
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Checking…") }
        }
    }

    /// What a pasted token needs, in the names GitLab's token form uses. Matches `TokenInfo.missingScopes`.
    private var scopesHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Legacy token").font(.headline)
            Text("Scopes: read_api and self_rotate")
            Text("Fine-grained token").font(.headline).padding(.top, 4)
            Text("Group and project access: all memberships, with Package: Read and Group: Read")
            Text("User: Group: Read, and Personal Access Token: Read and Rotate")
            Text("Create… fills in a legacy token for you.").foregroundStyle(.secondary).padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280, alignment: .leading)
        .padding()
    }

    private var account: String {
        if let signedIn { return "@\(signedIn.username)" }
        return tokenInUse == nil ? "" : "Token saved"
    }

    @ViewBuilder private var lastCheck: some View {
        if let lastCheck = model.lastCheck {
            Text(lastCheck.formatted(date: .abbreviated, time: .shortened))
        } else {
            HStack(spacing: 6) {
                Text("Not yet")
                Button { Task { await model.restartRenewal() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Check now")
            }
        }
    }

    private func project(_ index: URL) -> some View {
        let snippet = """
            [[tool.uv.index]]
            name = "gitlab"
            url = "\(index.withoutUserInfo.absoluteString)"
            authenticate = "always"
            """
        return DisclosureGroup(isExpanded: $showProject) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("uv has the token. A project uses the registry once its pyproject.toml has this:")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snippet, forType: .string)
                    }
                    .controlSize(.small)
                }
                CodeText(snippet)
            }
            .padding(.top, 4)
        } label: {
            // On macOS only the arrow toggles a disclosure group; this makes the whole row do it.
            Text("Use in a project")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation { showProject.toggle() } }
        }
    }

    // MARK: Actions

    private func perform(_ fix: Health.Fix) {
        switch fix {
        case .newToken: hosted ? signIn() : createToken()
        case .saveRescued: Task { await model.saveRescued() }
        case .approveLoginItem: SMAppService.openSystemSettingsLoginItems()
        case .turnOnRenewal, .restartRenewal: Task { await model.restartRenewal() }
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case .installUV: NSWorkspace.shared.open(URL(string: "https://docs.astral.sh/uv/getting-started/installation/")!)
        case .retry: Task { await model.refresh() }
        }
    }

    private func createToken() {
        guard let gitlab = typedGitLab else { return }
        NSWorkspace.shared.open(gitlab.newTokenURL(description: Model.tokenDescription))
    }

    private func signIn() {
        guard let gitlab else { return }
        model.notice = nil
        Task {
            do {
                guard let token = try await BrowserSignIn.run(SignIn(app: .gitLabCom)) else { return }
                // A sign-in this one replaces won't be used anymore.
                if let old = signedIn?.token, !old.isEmpty { Task { await Model.revoke(old, .gitLabCom) } }
                signedIn = SignedIn(token: token, username: try await gitlab.username(token))
            } catch {
                model.notice = .error(error)
            }
        }
    }

    private func save() async {
        guard let registry = selected, let tokenInUse else { return }
        model.notice = nil
        let firstSetup = model.index == nil
        do {
            if let conflict {
                let uv = try UV.locate()
                try await model.updateConfig { try UVConfig.fix(path: conflict.path, index: registry.indexURL, validate: uv.checkConfig) }
                self.conflict = nil
            }
            if hosted, let signedIn {
                do {
                    try await model.save(signedIn: signedIn.token, app: .gitLabCom, index: registry.indexURL, registryName: registry.group)
                } catch let found as UVConfigConflict {
                    throw found
                } catch {
                    self.signedIn = nil  // revoked, so signing in again is the way on
                    throw error
                }
                self.signedIn = nil
            } else {
                try await model.save(token: tokenInUse, index: registry.indexURL, registryName: registry.group)
            }
            token = ""
            // The step setup can't do for you, shown while it's still fresh.
            if firstSetup { showProject = true }
        } catch let found as UVConfigConflict {
            conflict = found
        } catch {
            model.notice = .error(error)
        }
    }

    private var lookupKey: String { "\(gitlab?.api.absoluteString ?? "")\n\(tokenInUse ?? "")" }

    private func findRegistries() async {
        guard lookupKey != checked else { return }
        checked = lookupKey
        conflict = nil
        lookup = .idle
        scopeWarning = nil
        guard let tokenInUse, tokenInUse.count >= 20, let gitlab else {
            registries = []
            selected = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))  // wait for typing or pasting to settle
        guard !Task.isCancelled else { return }

        lookup = .searching
        do {
            // An OAuth token isn't an access token, and Save creates one with the right permissions.
            if tokenInUse != signedIn?.token {
                let info = try await gitlab.tokenInfo(tokenInUse)
                if let missing = Model.missingScopes(info) {
                    lookup = .failed(missing, isBug: false)
                    return
                }
                scopeWarning = Model.extraScopes(info)
            }
            let found = try await gitlab.registries(tokenInUse)
            guard !Task.isCancelled else { return }
            registries = found
            selected = found.first { $0.indexURL == model.index?.withoutUserInfo } ?? found.first
            lookup = found.isEmpty ? .failed("This token can't see any group with Python packages.", isBug: false) : .idle
            // Right after signing in with only one registry to pick, there's nothing left to ask.
            // A uv.toml that needs a look stops the save and shows its changes.
            if found.count == 1, signedIn != nil, tokenInUse == signedIn?.token { await save() }
        } catch {
            if !Task.isCancelled { lookup = .failed(error.localizedDescription, isBug: BugReport.isBug(error)) }
        }
    }
}

struct SignedIn: Equatable {
    let token: String
    let username: String
}

private let previewIndex = URL(string: "https://gitlab.com/api/v4/groups/1/-/packages/pypi/simple")!
private let previewExpiry = Day.adding(180, to: Day.today())
private let previewRegistries = [
    Registry(group: "acme", indexURL: previewIndex),
    Registry(group: "acme-labs", indexURL: URL(string: "https://gitlab.com/api/v4/groups/2/-/packages/pypi/simple")!),
]

#Preview("New") {
    RootView(model: Model(index: nil, token: .loading))
}

#Preview("New, signed in") {
    RootView(model: Model(index: nil, token: .loading), registries: previewRegistries, signedIn: "jdoe")
}

#Preview("New, self-hosted") {
    RootView(model: Model(index: nil, token: .loading), registries: previewRegistries, hosted: false)
}

#Preview("Signed in") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry)), registries: previewRegistries)
}

#Preview("Off in Login Items") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry), agent: .disabled), registries: previewRegistries)
}

#Preview("Token rejected") {
    RootView(model: Model(index: previewIndex, token: .rejected))
}

#Preview("Error") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry),
                          notice: Notice(text: "uv auth login failed: error: Failed to parse: ~/.config/uv/uv.toml", isError: true, isBug: true)),
             registries: previewRegistries)
}

#Preview("Saving") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry), step: "Saving the token to the keychain…"),
             registries: previewRegistries)
}

#Preview("Long error") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry),
                          notice: Notice(text: "uv wouldn't accept the change to uv.toml, so it was left as it is.\n"
                              + "error: Failed to parse: uv.toml\nCaused by: TOML parse error at line 1, column 1\n"
                              + "unknown field `preview-features`, expected one of "
                              + Array(repeating: "`required-version`, `native-tls`, `offline`, `no-cache`, `cache-dir`", count: 12).joined(separator: ", "),
                              isError: true, isBug: true)),
             registries: previewRegistries)
}

#Preview("Outside Applications") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry), agent: .off, mayInstallAgent: false))
}
