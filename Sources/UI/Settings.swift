import Core
import Foundation
import os

public let log = Logger(subsystem: "io.github.jvacek.uv-gitlab-auth", category: "app")

public enum Settings {
    private static var defaults: UserDefaults { .standard }

    public static var indexURL: URL? {
        get { defaults.string(forKey: "indexURL").flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: "indexURL") }
    }

    /// The group path of the registry, shown instead of its URL.
    static var registryName: String? {
        get { defaults.string(forKey: "registryName") }
        set { defaults.set(newValue, forKey: "registryName") }
    }

    /// When the background run last checked the token. Only that run sets it, so it shows whether
    /// launchd really runs the job.
    static var lastCheck: Date? {
        get { defaults.object(forKey: "lastCheck") as? Date ?? legacyLastRun }
        set { defaults.set(newValue, forKey: "lastCheck") }
    }

    /// Before 0.4 runs were kept as text that starts with the date, like "2 Dec 2026 at 1:13: nothing to do".
    private static var legacyLastRun: Date? {
        defaults.string(forKey: "lastRun").flatMap(legacyRunDate)
    }

    static func legacyRunDate(_ text: String) -> Date? {
        guard let date = text.components(separatedBy: ": ").first else { return nil }
        return try? Date(date, strategy: Date.FormatStyle(date: .abbreviated, time: .shortened))
    }

    static var rescueFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "uv-gitlab-auth/unsaved-token")
    }

    public static func recordRun(_ what: String) {
        lastCheck = Date()
        defaults.removeObject(forKey: "lastRun")
        log.info("\(what, privacy: .public)")
    }
}

extension Renewer {
    /// The renewer for a saved registry: its GitLab, uv's keychain and the app's rescue file.
    public init(index: URL) throws {
        self.init(api: try GitLab(indexURL: index), store: try UV.locate(), index: index, rescueFile: Settings.rescueFile)
    }
}
