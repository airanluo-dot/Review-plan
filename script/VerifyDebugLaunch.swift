// Use Launch Services for the real Debug bundle. Never ask a user's open
// library to quit, activate a window, or count a different running instance.
import AppKit
import Foundation

enum LaunchFailure: Error { case app, identity, startup, termination }

@main enum VerifyDebugLaunch {
    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw LaunchFailure.app }
        let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let release = app.deletingLastPathComponent().lastPathComponent == "Release"
        let environment = ProcessInfo.processInfo.environment
        let id = release ? "io.github.airanluo-dot.ReviewPlan" : "io.github.airanluo-dot.ReviewPlan.Dev"
        guard
            !release
                || (environment["GITHUB_ACTIONS"] == "true" && environment["RUNNER_ENVIRONMENT"] == "github-hosted"
                    && NSUserName() == "runner"),
            app.pathComponents.contains("ReviewPlan.noindex"),
            app.lastPathComponent == (release ? "ReviewPlan.app" : "ReviewPlan Dev.app"),
            app.deletingLastPathComponent().lastPathComponent == (release ? "Release" : "Debug"),
            Bundle(url: app)?.bundleIdentifier == id
        else { throw LaunchFailure.app }
        let prior = Set(NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        configuration.environment = ["REVIEW_PLAN_TEST_PROFILE": UUID().uuidString]
        let process = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        guard process.bundleIdentifier == id, !prior.contains(process.processIdentifier),
            process.bundleURL?.resolvingSymlinksInPath().path == app.path
        else {
            throw LaunchFailure.identity
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(16))
        while !process.isFinishedLaunching && !process.isTerminated && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !process.isTerminated, process.isFinishedLaunching else {
            if !process.isTerminated { _ = process.terminate() }
            throw LaunchFailure.startup
        }
        try await Task.sleep(for: .seconds(2))
        guard !process.isTerminated else { throw LaunchFailure.startup }
        print(
            "LAUNCH \(release ? "Release" : "Debug") arm64 isolated-profile=\(!release) finished=true preexisting-instances-preserved=\(prior.count)"
        )
        guard process.terminate() else { throw LaunchFailure.termination }
        let close = ContinuousClock.now.advanced(by: .seconds(10))
        while !process.isTerminated && ContinuousClock.now < close {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard process.isTerminated else { throw LaunchFailure.termination }
        print("LAUNCH closed-only-test-instance=true force-quit=false")
    }
}
