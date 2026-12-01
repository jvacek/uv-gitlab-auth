import Foundation
import ServiceManagement

/// The launch agent inside the app bundle that runs the daily renewal.
enum Agent {
    static var service: SMAppService { .agent(plistName: "io.github.jvacek.uv-gitlab-auth.renew.plist") }

    static func enable() throws {
        if service.status != .enabled {
            try service.register()
        }
    }

    static var statusText: String {
        switch service.status {
        case .enabled: "On"
        case .requiresApproval: "Waiting for approval in System Settings › Login Items"
        case .notRegistered: "Off"
        case .notFound: "Missing from the app bundle"
        @unknown default: "Unknown"
        }
    }

    /// The Python CLI this app replaces ran its own launch agent and kept its index URL in a file.
    enum LegacyCLI {
        static let label = "io.github.jvacek.uv-gitlab-auth"
        static let home = FileManager.default.homeDirectoryForCurrentUser
        static let plist = home.appending(path: "Library/LaunchAgents/\(label).plist")
        static let config = home.appending(path: ".config/uv-gitlab-auth/config.json")

        static var indexURL: URL? {
            guard let data = try? Data(contentsOf: config),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let url = json["index_url"] as? String
            else { return nil }
            return URL(string: url)
        }

        static func remove() {
            guard FileManager.default.fileExists(atPath: plist.path) else { return }
            let launchctl = Process()
            launchctl.executableURL = URL(filePath: "/bin/launchctl")
            launchctl.arguments = ["bootout", "gui/\(getuid())/\(label)"]
            do {
                try launchctl.run()
                launchctl.waitUntilExit()
            } catch {
                log.error("launchctl bootout failed: \(error, privacy: .public)")
            }
            try? FileManager.default.removeItem(at: plist)
            try? FileManager.default.removeItem(at: config)
            log.info("Removed the CLI's launch agent")
        }
    }
}
