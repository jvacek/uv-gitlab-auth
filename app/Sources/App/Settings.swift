import Foundation
import os

let log = Logger(subsystem: "io.github.jvacek.uv-gitlab-auth", category: "app")

enum Settings {
    private static var defaults: UserDefaults { .standard }

    static var indexURL: URL? {
        get { defaults.string(forKey: "indexURL").flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: "indexURL") }
    }

    /// What the last background run did, shown in the setup window.
    static var lastRun: String? {
        get { defaults.string(forKey: "lastRun") }
        set { defaults.set(newValue, forKey: "lastRun") }
    }

    static var rescueFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "uv-gitlab-auth/unsaved-token")
    }

    static func recordRun(_ what: String) {
        lastRun = "\(Date().formatted(date: .abbreviated, time: .shortened)): \(what)"
        log.info("\(what, privacy: .public)")
    }
}
