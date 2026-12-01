import Foundation
import ServiceManagement

/// The launch agent inside the app bundle that runs the daily renewal.
enum Agent {
    static let label = "io.github.jvacek.uv-gitlab-auth.renew"
    static var service: SMAppService { .agent(plistName: "\(label).plist") }

    static func enable() throws {
        if service.status != .enabled {
            try service.register()
        }
    }

    /// Where the daily renewal stands, from both the Login Items registration and launchd itself.
    enum State: Equatable {
        case running
        case notLoaded
        case requiresApproval
        case off
        case notFound

        static var current: State {
            switch service.status {
            case .enabled: isLoaded ? .running : .notLoaded
            case .requiresApproval: .requiresApproval
            case .notRegistered: .off
            case .notFound: .notFound
            @unknown default: .notFound
            }
        }

        var isOK: Bool { self == .running }

        var text: String {
            switch self {
            case .running: "On"
            case .notLoaded: "Turned on, but launchd hasn't loaded it. Log out and back in."
            case .requiresApproval: "Waiting for approval in System Settings › Login Items"
            case .off: "Off"
            case .notFound: "Missing from the app bundle"
            }
        }
    }

    /// Whether launchd has the job in this user's GUI domain, which is what actually runs it.
    private static var isLoaded: Bool {
        let launchctl = Process()
        launchctl.executableURL = URL(filePath: "/bin/launchctl")
        launchctl.arguments = ["print", "gui/\(getuid())/\(label)"]
        launchctl.standardOutput = FileHandle.nullDevice
        launchctl.standardError = FileHandle.nullDevice
        do {
            try launchctl.run()
            launchctl.waitUntilExit()
            return launchctl.terminationStatus == 0
        } catch {
            log.error("launchctl print failed: \(error, privacy: .public)")
            return false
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
