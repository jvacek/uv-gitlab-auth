import Core
import SwiftUI

/// A section footer: grouped forms right-align footers in full-strength text, which reads like body copy.
struct Footnote: View {
    let text: String
    let color: Color
    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
    }
}

/// Code or a path, set apart from the prose around it and easy to copy.
struct CodeText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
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

/// Buttons pinned under a scrolling form, with the result of the last action above them.
struct ActionBar<Content: View>: View {
    let notice: Notice?
    let content: Content

    init(notice: Notice?, @ViewBuilder content: () -> Content) {
        self.notice = notice
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let notice {
                Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(notice.isError ? Color.red : Color.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack { content }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

extension TokenState {
    var isOK: Bool {
        if case .ok = self { true } else { false }
    }
}

extension Health.Tone {
    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .bad: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .good: .green
        case .warning: .orange
        case .bad: .red
        }
    }
}

extension Health.Fix {
    var title: String {
        switch self {
        case .newToken: "Create a new token"
        case .saveRescued: "Save it now"
        case .approveLoginItem: "Open Login Items"
        case .turnOnRenewal: "Turn on renewal"
        case .restartRenewal: "Restart renewal"
        case .showInFinder: "Show in Finder"
        case .installUV: "Install uv"
        }
    }
}

#Preview("Conflict diff") {
    DiffView(lines: Diff.lines(
        "preview-features = [\"native-auth\"]\n\n[[index]]\nname = \"gitlab\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/1/-/packages/pypi/simple\"\nauthenticate = \"always\"\n",
        "preview-features = [\"native-auth\"]\n\n[[index]]\nname = \"gitlab\"\nurl = \"https://__token__@gitlab.com/api/v4/groups/1/-/packages/pypi/simple\"\nauthenticate = \"always\"\nexplicit = true\n"
    ))
    .padding()
    .frame(width: windowSize.width)
}
