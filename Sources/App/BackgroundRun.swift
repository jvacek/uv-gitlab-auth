import AppKit
import Core
import Sparkle
import UI

/// The daily run: renew the token if it's due, then install any app update. No UI.
@MainActor
public final class BackgroundRun: NSObject, SPUUpdaterDelegate {
    private static var current: BackgroundRun?
    private static let timeout: TimeInterval = 300
    private var updater: SPUUpdater?

    public static func start() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let run = BackgroundRun()
        current = run
        Task {
            await run.renew()
            run.checkForUpdates()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { NSApp.terminate(nil) }
        app.run()
    }

    private func renew() async {
        guard let index = Settings.indexURL else {
            log.info("Not set up yet, nothing to renew")
            return
        }
        do {
            guard let uv = UV.find() else { throw AppError(message: "uv isn't installed anymore.") }
            let renewer = Renewer(
                api: try GitLab(indexURL: index), store: uv, index: index, rescueFile: Settings.rescueFile
            )
            switch try await renewer.run(today: Day.today()) {
            case .notDue(let expiresAt):
                Settings.recordRun("nothing to do, the token expires \(expiresAt.map(Day.format) ?? "never")")
            case .renewed(let expiresAt):
                Settings.recordRun("renewed the token, it now expires \(Day.format(expiresAt))")
            }
        } catch is RenewalInProgress {
            Settings.recordRun("skipped, another renewal was running")
        } catch let error as URLError {
            // Offline runs stay quiet; the next run tries again.
            Settings.recordRun("couldn't reach GitLab (\(error.localizedDescription))")
        } catch {
            Settings.recordRun("failed: \(error.localizedDescription)")
            await Notifier.post("Couldn't renew your GitLab token. Open uv GitLab Auth to see why.")
        }
    }

    private func checkForUpdates() {
        let updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main,
            userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: self
        )
        do {
            try updater.start()
        } catch {
            log.error("Sparkle didn't start: \(error, privacy: .public)")
            NSApp.terminate(nil)
            return
        }
        self.updater = updater
        // The agent runs daily, but updates are checked only as often as SUScheduledCheckInterval says.
        if let last = updater.lastUpdateCheckDate, -last.timeIntervalSinceNow < updater.updateCheckInterval {
            NSApp.terminate(nil)
            return
        }
        updater.checkForUpdatesInBackground()
    }

    public nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in NSApp.terminate(nil) }
    }

    public nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        log.error("Update check failed: \(error, privacy: .public)")
        Task { @MainActor in NSApp.terminate(nil) }
    }

    /// The update is downloaded and installs when this process quits, without relaunching it.
    public nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        log.info("Installing \(item.displayVersionString, privacy: .public) on quit")
        Task { @MainActor in NSApp.terminate(nil) }
        return false
    }
}
