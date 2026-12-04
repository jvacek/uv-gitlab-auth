import Core
import Foundation
import ServiceManagement

/// The daily renewal: a plain launch agent in ~/Library/LaunchAgents that runs this app with --renew.
///
/// Not an SMAppService agent: for an app without a Team ID, macOS pins those to the executable's
/// code hash, and after an update it can't move the pin, so the job never starts again.
enum Agent {
    static let label = "io.github.jvacek.uv-gitlab-auth.renewal"

    static var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist")
    }

    private static var domain: String { "gui/\(getuid())" }

    /// The SMAppService agent that versions before 0.4 registered.
    private static var oldService: SMAppService { .agent(plistName: "io.github.jvacek.uv-gitlab-auth.renew.plist") }

    /// Runs the app, or once the app is gone, removes the job, so deleting the app leaves nothing
    /// behind, however it was deleted. Gets the executable, the job file and the label as $0 to $2.
    static let script = #"[ -x "$0" ] && exec "$0" --renew; /bin/rm -f "$1"; /bin/launchctl bootout "gui/$(/usr/bin/id -u)/$2""#

    /// The job as this copy of the app wants it: its own executable, at login and every day at 10:00.
    private static var job: NSDictionary {
        [
            "Label": label,
            "ProgramArguments": ["/bin/sh", "-c", script, Bundle.main.executablePath ?? "", plist.path, label],
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? ""],
            "StartCalendarInterval": ["Hour": 10, "Minute": 0],
            "RunAtLoad": true,
        ]
    }

    /// Writes the job and loads it, which also runs it once. Removes the agent older versions used.
    static func install() async throws {
        guard mayInstall else {
            throw AppError(message: "Renewal only runs from the Applications folder. Move uv GitLab Auth there and open it again.", isBug: false)
        }
        if oldService.status != .notRegistered { try? await oldService.unregister() }
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist)
        _ = launchctl(["bootout", "\(domain)/\(label)"])
        let (status, output) = launchctl(["bootstrap", domain, plist.path])
        guard status == 0 else {
            throw AppError(message: "launchctl couldn't load the renewal job: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// The job runs the app from where it was when the job was installed, so only a copy in an
    /// Applications folder may install it. A copy anywhere else still opens; it just leaves the job
    /// alone. That keeps a build in a repo from taking renewal over from the installed app.
    /// Launch with `-allowAnyLocation YES` to let such a copy install the job anyway.
    static var mayInstall: Bool {
        mayInstall(
            bundlePath: Bundle.main.bundlePath,
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            allowAnyLocation: UserDefaults.standard.bool(forKey: "allowAnyLocation")
        )
    }

    static func mayInstall(bundlePath: String, home: String, allowAnyLocation: Bool) -> Bool {
        // A quarantined app opened from Downloads or a disk image runs from a random read-only copy
        // that macOS deletes later. Not even the override may point the job there.
        guard !bundlePath.contains("/AppTranslocation/") else { return false }
        return allowAnyLocation || ["/Applications/", "\(home)/Applications/"].contains { bundlePath.hasPrefix($0) }
    }

    /// Installs the job again when it isn't loaded or points somewhere else, like after the app moved.
    /// Returns whether it tried.
    static func repairIfNeeded() async -> Bool {
        let state = State.current
        guard mayInstall, state != .disabled, state != .running || NSDictionary(contentsOf: plist) != job else { return false }
        do { try await install() } catch { log.error("\(error.localizedDescription, privacy: .public)") }
        return true
    }

    /// Where the daily renewal stands, from the job file, Login Items and launchd itself.
    enum State: Equatable {
        case running
        /// launchd has the job but its last start failed.
        case cantStart
        case notLoaded
        /// Turned off in System Settings › Login Items.
        case disabled
        case off

        static var current: State {
            guard FileManager.default.fileExists(atPath: plist.path) else { return .off }
            let disabled = launchctl(["print-disabled", domain]).output
            let (status, job) = launchctl(["print", "\(domain)/\(label)"])
            return State(disabledList: disabled, printStatus: status, printOutput: job)
        }

        /// From `launchctl print-disabled` and `launchctl print` for the job.
        init(disabledList: String, printStatus: Int32, printOutput: String) {
            if disabledList.contains("\"\(label)\" => disabled") {
                self = .disabled
            } else if printStatus != 0 {
                self = .notLoaded
            } else {
                self = printOutput.contains("job state = spawn failed") ? .cantStart : .running
            }
        }
    }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch {
            log.error("launchctl \(arguments.first ?? "", privacy: .public) failed: \(error, privacy: .public)")
            return (-1, "")
        }
    }
}
