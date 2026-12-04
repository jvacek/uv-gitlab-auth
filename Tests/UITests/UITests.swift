import Foundation
import Testing

@testable import UI

let index = URL(string: "https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple")!

func daysAgo(_ days: Int) -> Date { Date().addingTimeInterval(-Double(days) * 86400) }

@MainActor @Suite struct Verdicts {
    @Test(arguments: [
        (TokenState.noUV, Agent.State.running, Health.Tone.bad, Health.Fix?.some(.installUV)),
        (.rejected, .running, .bad, .newToken),
        (.unreachable("offline"), .running, .warning, .retry),
        (.failed("uv auth token failed"), .running, .bad, .newToken),
        (.rescued, .running, .warning, .saveRescued),
        (.ok(expiresAt: nil), .running, .good, nil),
        (.ok(expiresAt: nil), .cantStart, .warning, .restartRenewal),
        (.ok(expiresAt: nil), .notLoaded, .warning, .restartRenewal),
        (.ok(expiresAt: nil), .disabled, .warning, .approveLoginItem),
        (.ok(expiresAt: nil), .off, .warning, .turnOnRenewal),
    ])
    func verdict(token: TokenState, agent: Agent.State, tone: Health.Tone, fix: Health.Fix?) {
        let health = Model(index: index, token: token, agent: agent).health
        #expect(health?.tone == tone)
        #expect(health?.fix == fix)
    }

    @Test(arguments: [
        (Agent.State.running, 0, Health.Fix?.none),
        (.running, 5, .showInFinder),
        (.off, 0, .showInFinder),
        (.cantStart, 0, .showInFinder),
    ])
    func outsideApplications(agent: Agent.State, lastCheckDaysAgo days: Int, fix: Health.Fix?) {
        let model = Model(index: index, token: .ok(expiresAt: nil), agent: agent, lastCheck: daysAgo(days), mayInstallAgent: false)
        #expect(model.health?.fix == fix)
    }

    @Test func waitsForTheToken() {
        #expect(Model(index: index, token: .loading).health == nil)
    }

    @Test(arguments: [(nil, false), (0, false), (1, false), (5, true)])
    func staleCheck(daysAgo days: Int?, stale: Bool) {
        let health = Model(index: index, token: .ok(expiresAt: nil), agent: .running, lastCheck: days.map(daysAgo)).health
        #expect(health?.fix == (stale ? .restartRenewal : nil))
    }
}

@Suite struct LaunchdState {
    let label = Agent.label

    @Test func disabledInLoginItems() {
        let list = "disabled services = {\n\t\t\"\(label)\" => disabled\n\t}"
        #expect(Agent.State(disabledList: list, printStatus: 0, printOutput: "") == .disabled)
    }

    @Test func enabledAndLoaded() {
        let list = "disabled services = {\n\t\t\"\(label)\" => enabled\n\t}"
        #expect(Agent.State(disabledList: list, printStatus: 0, printOutput: "state = not running") == .running)
    }

    @Test func otherJobDisabled() {
        let list = "\"\(label).other\" => disabled"
        #expect(Agent.State(disabledList: list, printStatus: 0, printOutput: "") == .running)
    }

    @Test func notLoaded() {
        #expect(Agent.State(disabledList: "", printStatus: 113, printOutput: "Could not find service") == .notLoaded)
    }

    @Test func spawnFailed() {
        #expect(Agent.State(disabledList: "", printStatus: 0, printOutput: "\tjob state = spawn failed\n") == .cantStart)
    }
}

@Suite struct InstallLocation {
    @Test(arguments: [
        ("/Applications/uv GitLab Auth.app", false, true),
        ("/Users/me/Applications/uv GitLab Auth.app", false, true),
        ("/Users/me/Developer/uv-gitlab-auth/build/uv GitLab Auth.app", false, false),
        ("/Users/me/Developer/uv-gitlab-auth/build/uv GitLab Auth.app", true, true),
        ("/Users/me/Downloads/uv GitLab Auth.app", false, false),
        ("/Applications Old/uv GitLab Auth.app", false, false),
        ("/private/var/folders/x/AppTranslocation/ABC/d/uv GitLab Auth.app", false, false),
        ("/private/var/folders/x/AppTranslocation/ABC/d/uv GitLab Auth.app", true, false),
    ])
    func mayInstall(bundlePath: String, allowAnyLocation: Bool, expected: Bool) {
        #expect(Agent.mayInstall(bundlePath: bundlePath, home: "/Users/me", allowAnyLocation: allowAnyLocation) == expected)
    }
}

@Suite struct RenewalJob {
    /// Runs the job's script the way launchd does, and says whether the job file is still there.
    func run(executable: String) throws -> Bool {
        let plist = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).plist")
        try Data().write(to: plist)
        defer { try? FileManager.default.removeItem(at: plist) }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", Agent.script, executable, plist.path, "io.github.jvacek.uv-gitlab-auth.test-\(UUID().uuidString)"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return FileManager.default.fileExists(atPath: plist.path)
    }

    @Test func runsTheApp() throws {
        #expect(try run(executable: "/usr/bin/true"))
    }

    @Test func removesItselfOnceTheAppIsGone() throws {
        #expect(try !run(executable: "/Applications/Deleted Since.app/Contents/MacOS/uv-gitlab-auth"))
    }
}

@Suite struct LegacyLastRun {
    @Test func readsTheDateItWrote() throws {
        let written = Date(timeIntervalSince1970: 1_796_000_000)
        let text = "\(written.formatted(date: .abbreviated, time: .shortened)): nothing to do, the token expires never"
        let read = try #require(Settings.legacyRunDate(text))
        #expect(abs(read.timeIntervalSince(written)) < 60)
    }

    @Test func ignoresText() {
        #expect(Settings.legacyRunDate("nothing to do") == nil)
    }
}
