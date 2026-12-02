import AppKit
import Core
import ServiceManagement
import Sparkle
import SwiftUI

public struct SetupApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    public init() {}

    public var body: some Scene {
        Window("uv GitLab Auth", id: "setup") {
            SetupView().frame(width: 520)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updaterController.checkForUpdates(nil) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct TokenStatus {
    var name = ""
    var expires = "never"
    var renewsFrom = "never"
    var error: String?
}

enum Lookup: Equatable {
    case idle
    case searching
    case failed(String)
}

struct SetupView: View {
    private static var savedIndex: URL? { Settings.indexURL }

    /// The registry already set up, kept as state so the window catches up after Save.
    @State private var existingIndex = savedIndex

    @State private var server = savedIndex.flatMap { try? GitLab(indexURL: $0).server } ?? "https://gitlab.com"
    @State private var token = ""
    @State private var registries: [Registry] = []
    @State private var selected: Registry?
    @State private var lookup = Lookup.idle
    @State private var conflict: UVConfigConflict?
    @State private var status: TokenStatus?
    @State private var message: (text: String, isError: Bool)?
    @State private var busy = false
    @State private var agent = Agent.State.current

    private var pastedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var gitlab: GitLab? {
        let text = server.trimmingCharacters(in: .whitespaces)
        let url = URL(string: text.contains("://") ? text : "https://\(text)")
        guard let url, url.host() != nil else { return nil }
        return try? GitLab(server: url)
    }

    /// The registry Save would use: the one picked for a new token, or else the current one.
    private var indexURL: URL? {
        pastedToken.isEmpty ? existingIndex : selected?.indexURL
    }

    var body: some View {
        Form {
            Section {
                TextField("Server", text: $server, prompt: Text("https://gitlab.com"))
            } header: {
                Text("GitLab")
            } footer: {
                if gitlab == nil { Text("Enter the https address of a GitLab server.").foregroundStyle(.red) }
            }

            Section {
                Button("Create a token on GitLab…") {
                    if let gitlab { NSWorkspace.shared.open(gitlab.newTokenURL) }
                }
                .disabled(gitlab == nil)
                SecureField("Token", text: $token, prompt: Text("Paste it here"))
            } header: {
                Text("Token")
            } footer: {
                Text(existingIndex == nil
                    ? "GitLab opens with the name and scopes filled in. Any expiry works."
                    : "GitLab opens with the name and scopes filled in. Any expiry works. Leave the field empty to keep the token you already have.")
            }

            Section("Registry") { registrySection }

            if let conflict { conflictSection(conflict) }

            if let status { statusSection(status) }

            if let message {
                Text(message.text)
                    .foregroundStyle(message.isError ? .red : .secondary)
                    .textSelection(.enabled)
            }

            HStack {
                if agent == .requiresApproval {
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
                Spacer()
                Button("Test uv") { Task { await testUV() } }
                    .disabled(busy || existingIndex == nil)
                Button("Renew now") { Task { await renewNow() } }
                    .disabled(busy || status == nil || status?.error != nil)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || indexURL == nil || conflict != nil)
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        // Approving the agent in System Settings happens outside the app; catch up on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            agent = Agent.State.current
        }
        .task(id: "\(server)\n\(token)") { await findRegistries() }
        // A conflict is about one registry; picking another must not leave Save disabled.
        .onChange(of: indexURL) { _ in conflict = nil }
    }

    @ViewBuilder private var registrySection: some View {
        if pastedToken.isEmpty {
            if let current = existingIndex {
                LabeledContent("Current") { Text(current.absoluteString).truncationMode(.middle).lineLimit(1) }
            } else {
                Text("Paste a token to find the registries it can read.").foregroundStyle(.secondary)
            }
        } else {
            switch lookup {
            case .searching:
                HStack { ProgressView().controlSize(.small); Text("Looking for registries…") }
            case .failed(let reason):
                Text(reason).foregroundStyle(.red)
            case .idle where registries.count > 1:
                Picker("Group", selection: $selected) {
                    ForEach(registries, id: \.self) { Text($0.group).tag(Optional($0)) }
                }
            case .idle:
                if let only = registries.first { LabeledContent("Group", value: only.group) }
            }
        }
    }

    private func conflictSection(_ conflict: UVConfigConflict) -> some View {
        Section {
            LabeledContent("File") { CodeText(conflict.path.path) }
            DiffView(lines: conflict.diff)
            HStack {
                Text("Only these lines change. The username tells uv which keychain entry holds the token, and explicit keeps uv from searching this registry in projects that don't use it.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Update it") { Task { await fixAndSave(conflict) } }
            }
        } header: {
            Text("Your uv settings need two small changes")
        }
    }

    private func statusSection(_ status: TokenStatus) -> some View {
        Section("Status") {
            if let error = status.error {
                Text(error).foregroundStyle(.red)
            } else {
                LabeledContent("Token", value: status.name)
                LabeledContent("Expires", value: status.expires)
                LabeledContent("Renews from", value: status.renewsFrom)
            }
            LabeledContent("Background renewal") {
                Label(agent.text, systemImage: agent.isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(agent.isOK ? Color.secondary : Color.orange)
            }
            LabeledContent("Last check", value: Settings.lastRun ?? "Not yet")
        }
    }

    private func findRegistries() async {
        registries = []
        selected = nil
        lookup = .idle
        guard pastedToken.count >= 20, let gitlab else { return }
        try? await Task.sleep(for: .milliseconds(400))  // wait for typing or pasting to settle
        guard !Task.isCancelled else { return }

        lookup = .searching
        do {
            let info = try await gitlab.tokenInfo(pastedToken)
            guard info.missingScopes.isEmpty else {
                lookup = .failed("This token is missing the \(info.missingScopes.joined(separator: " and ")) scope. Create a new one.")
                return
            }
            let found = try await gitlab.registries(pastedToken)
            guard !Task.isCancelled else { return }
            registries = found
            selected = found.first { $0.indexURL == existingIndex?.withoutUserInfo } ?? found.first
            lookup = found.isEmpty ? .failed("This token can't see any group with Python packages.") : .idle
        } catch {
            if !Task.isCancelled { lookup = .failed(error.localizedDescription) }
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            guard let url = indexURL else { return }
            let gitlab = try GitLab(indexURL: url)
            guard let uv = UV.find() else {
                throw UVError(message: "uv isn't installed. Install it from docs.astral.sh/uv, then try again.")
            }
            let token = try chosenToken(uv: uv, index: url)
            let info = try await gitlab.tokenInfo(token)
            guard info.missingScopes.isEmpty else {
                throw UVError(message: "This token is missing the \(info.missingScopes.joined(separator: " and ")) scope. Create a new one.")
            }
            let changes: [String]
            do {
                changes = try UVConfig.configure(path: UVConfig.defaultPath, index: url)
            } catch let found as UVConfigConflict {
                conflict = found
                message = nil
                return
            }
            try uv.storeToken(token, index: url)
            Settings.indexURL = url
            existingIndex = url
            try? FileManager.default.removeItem(at: Settings.rescueFile)
            try Agent.enable()
            agent = Agent.State.current
            if await Notifier.requestPermission() {
                await Notifier.post("This is where you'll hear about it if your GitLab token can't be renewed.")
            }
            self.token = ""
            let changed = changes.map { "\n\(UVConfig.defaultPath.path): \($0)." }.joined()
            message = agent.isOK
                ? ("Saved. The token renews itself from now on.\(changed)", false)
                : ("Saved, but background renewal isn't running: \(agent.text)\(changed)", true)
            await refresh()
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    private func fixAndSave(_ found: UVConfigConflict) async {
        guard let url = indexURL else { return }
        do {
            try UVConfig.fix(path: found.path, index: url)
            conflict = nil
            await save()
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    /// The pasted token, or else one left from a failed renewal, or else the one uv already has.
    private func chosenToken(uv: UV, index: URL) throws -> String {
        if !pastedToken.isEmpty { return pastedToken }
        if let rescued = try? String(contentsOf: Settings.rescueFile, encoding: .utf8) { return rescued }
        do {
            return try uv.readToken(index: index)
        } catch {
            throw UVError(message: "Paste a token first.")
        }
    }

    private func renewNow() async {
        guard let url = Settings.indexURL, let gitlab = try? GitLab(indexURL: url), let uv = UV.find() else { return }
        busy = true
        defer { busy = false }
        do {
            let renewer = Renewer(api: gitlab, store: uv, index: url, rescueFile: Settings.rescueFile)
            if case .renewed(let expiresAt) = try await renewer.run(today: Day.today(), force: true) {
                Settings.recordRun("renewed the token by hand, it now expires \(Day.format(expiresAt))")
            }
            message = ("Renewed.", false)
        } catch {
            message = (error.localizedDescription, true)
        }
        await refresh()
    }

    private func testUV() async {
        guard let url = existingIndex else { return }
        guard let uv = UV.find() else {
            message = ("uv isn't installed.", true)
            return
        }
        busy = true
        defer { busy = false }
        message = ("Asking uv for a package from the registry…", false)
        do {
            try await Task.detached { try uv.checkIndex(url) }.value
            message = ("uv reached the registry with your token.", false)
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    private func refresh() async {
        agent = Agent.State.current
        guard let url = Settings.indexURL else { return }
        guard let uv = UV.find() else {
            status = TokenStatus(error: "uv isn't installed.")
            return
        }
        let gitlab: GitLab
        do {
            gitlab = try GitLab(indexURL: url)
        } catch {
            status = TokenStatus(error: error.localizedDescription)
            return
        }
        if FileManager.default.fileExists(atPath: Settings.rescueFile.path) {
            status = TokenStatus(error: "A renewed token couldn't be saved to the keychain. Click Save to save it now.")
            return
        }
        do {
            let info = try await gitlab.tokenInfo(try uv.readToken(index: url))
            status = TokenStatus(
                name: info.name,
                expires: info.expiresAt.map(Day.format) ?? "never",
                renewsFrom: Renewer.renewsFrom(info).map(Day.format) ?? "never"
            )
        } catch {
            status = TokenStatus(error: "\(error.localizedDescription) Paste a new token and click Save.")
        }
    }
}

/// Code or a path, set apart from the prose around it and easy to copy.
struct CodeText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A unified diff: removed lines in red, added lines in green.
struct DiffView: View {
    let lines: [DiffLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(Self.marker(line.kind) + " " + line.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .background(Self.background(line.kind))
                    .foregroundStyle(line.kind == .same ? .secondary : .primary)
            }
        }
        .font(.system(.callout, design: .monospaced))
        .textSelection(.enabled)
        .padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private static func marker(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .same: " "
        case .removed: "-"
        case .added: "+"
        }
    }

    private static func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .same: .clear
        case .removed: .red.opacity(0.18)
        case .added: .green.opacity(0.18)
        }
    }
}

#Preview("Conflict diff") {
    DiffView(lines: Diff.lines(
        "preview-features = [\"native-auth\"]\n\n[[index]]\nname = \"gitlab\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/1/-/packages/pypi/simple\"\nauthenticate = \"always\"\n",
        "preview-features = [\"native-auth\"]\n\n[[index]]\nname = \"gitlab\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/1/-/packages/pypi/simple\"\nauthenticate = \"always\"\nexplicit = true\n"
    ))
    .padding()
    .frame(width: 520)
}
