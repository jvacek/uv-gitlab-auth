import AppKit
import Sparkle
import SwiftUI
import UI

public struct SetupApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    public init() {}

    public var body: some Scene {
        Window("uv GitLab Auth", id: "setup") {
            RootView()
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About uv GitLab Auth") { showAbout() }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updaterController.checkForUpdates(nil) }
            }
        }
    }

    /// The standard About panel, with a link to the project in place of credits.
    private func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let credits = NSAttributedString(string: "github.com/jvacek/uv-gitlab-auth", attributes: [
            .link: URL(string: "https://github.com/jvacek/uv-gitlab-auth")!,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .paragraphStyle: centered,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
