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
            RootView().frame(width: windowSize.width, height: windowSize.height)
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
