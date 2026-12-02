import AppKit
import Core
import ServiceManagement
import SwiftUI

public let windowSize = CGSize(width: 420, height: 440)

enum Lookup: Equatable {
    case idle
    case searching
    case failed(String)
}

/// The app's one window: what's set up and whether it works, and the fields to set it up or change it.
public struct RootView: View {
    @StateObject private var model: Model
    /// Off in previews, which must not touch the network, launchd or the keychain.
    private let live: Bool

    @State private var server: String
    /// A newly pasted token. Empty means keep the one in the keychain.
    @State private var token = ""
    /// The token in the keychain, used to list registries when no new one is pasted.
    @State private var savedToken: String?
    @State private var lookup = Lookup.idle
    @State private var registries: [Registry] = []
    @State private var selected: Registry?
    @State private var conflict: UVConfigConflict?
    /// The server and token the registries were found for, so the lookup doesn't run again for them.
    @State private var checked = ""
    @State private var showProject = false

    public init() {
        _model = StateObject(wrappedValue: Model())
        _server = State(initialValue: Settings.indexURL.flatMap { try? GitLab(indexURL: $0).server } ?? "https://gitlab.com")
        live = true
    }

    /// Fixed state with registries already found, for previews.
    init(model: Model, registries: [Registry] = []) {
        _model = StateObject(wrappedValue: model)
        _server = State(initialValue: "https://gitlab.com")
        _registries = State(initialValue: registries)
        _selected = State(initialValue: registries.first { $0.indexURL == model.index } ?? registries.first)
        _checked = State(initialValue: "https://gitlab.com\n")
        live = false
    }

    private var pastedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tokenInUse: String? {
        if !pastedToken.isEmpty { return pastedToken }
        // The saved token belongs to the saved server. Never send it to another one.
        guard let index = model.index, let saved = try? GitLab(indexURL: index), saved.api == gitlab?.api else { return nil }
        return savedToken
    }

    private var gitlab: GitLab? {
        let text = server.trimmingCharacters(in: .whitespaces)
        let url = URL(string: text.contains("://") ? text : "https://\(text)")
        guard let url, url.host() != nil else { return nil }
        return try? GitLab(server: url)
    }

    private var hasChanges: Bool {
        !pastedToken.isEmpty || (selected != nil && selected?.indexURL != model.index?.withoutUserInfo)
    }

    public var body: some View {
        Form {
            Section { header }

            Section {
                TextField("Server", text: $server, prompt: Text("https://gitlab.com"))
                LabeledContent("Token") {
                    HStack {
                        SecureField("Token", text: $token, prompt: Text(model.index == nil ? "glpat-…" : "Saved"))
                            .labelsHidden()
                            .frame(minWidth: 200)
                        Button("Create…") { createToken() }
                            .disabled(gitlab == nil)
                    }
                }
                tokenCheck
                if lookup == .idle, !registries.isEmpty {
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
                if gitlab == nil {
                    Footnote("Enter an https address.", color: .red)
                } else if model.index == nil {
                    Footnote("Any token expiry works.")
                }
            }

            if let conflict {
                Section {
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
            ActionBar(notice: model.notice) {
                if model.index != nil {
                    Button("Test uv") { Task { await model.testUV() } }
                    Button("Renew now") { Task { await model.renewNow() } }
                        .disabled(!model.token.isOK)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button(conflict == nil ? "Save" : "Update and save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasChanges || selected == nil || lookup != .idle)
            }
            .disabled(model.busy)
        }
        .task {
            guard live else { return }
            await model.refresh()
            savedToken = model.currentToken()
        }
        .task(id: lookupKey) { if live { await findRegistries() } }
        // The diff is for one registry; Update and save must not apply a fix nobody saw.
        .onChange(of: selected) { _ in conflict = nil }
        // Login Items changes happen in System Settings; catch up on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if live { Task { await model.refreshAgent() } }
        }
    }

    // MARK: Parts

    @ViewBuilder private var header: some View {
        if model.index == nil {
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
                    if let fix = health.fix {
                        Button(fix.title) { perform(fix) }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Checking…") }
        }
    }

    @ViewBuilder private var tokenCheck: some View {
        switch lookup {
        case .searching:
            HStack { ProgressView().controlSize(.small); Text("Checking…") }
        case .failed(let reason):
            Label(reason, systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case .idle:
            EmptyView()
        }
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
                    Text("Add this to pyproject.toml:").font(.callout).foregroundStyle(.secondary)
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
        case .newToken: createToken()
        case .saveRescued: Task { await model.saveRescued() }
        case .approveLoginItem: SMAppService.openSystemSettingsLoginItems()
        case .turnOnRenewal, .restartRenewal: Task { await model.restartRenewal() }
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        case .installUV: NSWorkspace.shared.open(URL(string: "https://docs.astral.sh/uv/getting-started/installation/")!)
        }
    }

    private func createToken() {
        guard let gitlab else { return }
        // One token per Mac, so the description says which Mac this one is for.
        let mac = Host.current().localizedName ?? "a Mac"
        let description = "uv access to the private package registry from \(mac). Renewed automatically by uv GitLab Auth."
        NSWorkspace.shared.open(gitlab.newTokenURL(description: description))
    }

    private func save() async {
        guard let registry = selected, let tokenInUse else { return }
        model.notice = nil
        do {
            if let conflict {
                try UVConfig.fix(path: conflict.path, index: registry.indexURL)
                self.conflict = nil
            }
            try await model.save(token: tokenInUse, index: registry.indexURL, registryName: registry.group)
            savedToken = tokenInUse
            token = ""
        } catch let found as UVConfigConflict {
            conflict = found
        } catch {
            model.notice = Notice(text: error.localizedDescription, isError: true)
        }
    }

    private var lookupKey: String { "\(server)\n\(tokenInUse ?? "")" }

    private func findRegistries() async {
        guard lookupKey != checked else { return }
        checked = lookupKey
        conflict = nil
        lookup = .idle
        guard let tokenInUse, tokenInUse.count >= 20, let gitlab else {
            registries = []
            selected = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))  // wait for typing or pasting to settle
        guard !Task.isCancelled else { return }

        lookup = .searching
        do {
            let info = try await gitlab.tokenInfo(tokenInUse)
            if let missing = Model.missingScopes(info) {
                lookup = .failed(missing)
                return
            }
            let found = try await gitlab.registries(tokenInUse)
            guard !Task.isCancelled else { return }
            registries = found
            selected = found.first { $0.indexURL == model.index?.withoutUserInfo } ?? found.first
            lookup = found.isEmpty ? .failed("This token can't see any group with Python packages.") : .idle
        } catch {
            if !Task.isCancelled { lookup = .failed(error.localizedDescription) }
        }
    }
}

private let previewIndex = URL(string: "https://gitlab.com/api/v4/groups/1/-/packages/pypi/simple")!
private let previewExpiry = Day.adding(180, to: Day.today())
private let previewRegistries = [
    Registry(group: "acme", indexURL: previewIndex),
    Registry(group: "acme-labs", indexURL: URL(string: "https://gitlab.com/api/v4/groups/2/-/packages/pypi/simple")!),
]

#Preview("New") {
    RootView(model: Model(index: nil, token: .loading))
        .frame(width: windowSize.width, height: windowSize.height)
}

#Preview("New, token checked") {
    RootView(model: Model(index: nil, token: .loading), registries: previewRegistries)
        .frame(width: windowSize.width, height: windowSize.height)
}

#Preview("Signed in") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry)), registries: previewRegistries)
        .frame(width: windowSize.width, height: windowSize.height)
}

#Preview("Off in Login Items") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry), agent: .disabled), registries: previewRegistries)
        .frame(width: windowSize.width, height: windowSize.height)
}

#Preview("Token rejected") {
    RootView(model: Model(index: previewIndex, token: .failed(GitLabError.tokenRejected.localizedDescription)))
        .frame(width: windowSize.width, height: windowSize.height)
}

#Preview("Outside Applications") {
    RootView(model: Model(index: previewIndex, token: .ok(expiresAt: previewExpiry), agent: .off, mayInstallAgent: false))
        .frame(width: windowSize.width, height: windowSize.height)
}
