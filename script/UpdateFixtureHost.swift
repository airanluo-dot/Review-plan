// A distinct, temporary, sandboxed test bundle. This entry point is never
// compiled into ReviewPlan or into an installer distributed to users.
import AppKit
import Foundation

@MainActor final class FixtureDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        Task {
            try? await Task.sleep(for: .seconds(70))
            print("FIXTURE_TIMEOUT")
            NSApp.terminate(nil)
        }
        Task {
            do {
                let root = Bundle.main.bundleURL, info = Bundle.main.infoDictionary ?? [:]
                if info["ReviewPlanReleaseVersion"] as? String == "0.1.0" {
                    guard CommandLine.arguments.contains("--reviewplan-upgrade-from") else {
                        throw SoftwareUpdateFailure.launch
                    }
                    try await Task.sleep(for: .seconds(3))
                    NSApp.terminate(nil)
                    return
                }
                let resources = root.appendingPathComponent("Contents/Resources")
                let envelope = try Data(contentsOf: resources.appendingPathComponent("test-feed"))
                let zip = try Data(contentsOf: resources.appendingPathComponent("test-package"))
                let release = try SoftwareRelease.verified(envelope)
                try release.validateArchive(zip)
                let request = InstallerConnection()
                print("FIXTURE_START old=0.1.0-beta.2 target=\(release.version) bytes=\(zip.count)")
                fflush(stdout)
                do {
                    try await request.install(envelope: envelope, archive: zip + Data([0]), background: true)
                    throw SoftwareUpdateFailure.invalidApp
                } catch SoftwareUpdateFailure.archive {
                    print("FIXTURE_CORRUPT_REJECTED")
                }
                let mode = info["FixtureMode"] as? String
                do {
                    try await InstallerConnection().install(
                        envelope: envelope, archive: zip, background: mode != "foreground")
                    if mode == "rollback" { throw SoftwareUpdateFailure.invalidApp }
                } catch SoftwareUpdateFailure.launch where mode == "rollback" {
                    let restored = try Data(contentsOf: root.appendingPathComponent("Contents/Info.plist"))
                    let old =
                        try PropertyListSerialization.propertyList(from: restored, format: nil) as? [String: Any]
                    guard old?["ReviewPlanReleaseVersion"] as? String == "0.1.0-beta.2",
                        try Data(contentsOf: resources.appendingPathComponent("test-package")) == zip
                    else { throw SoftwareUpdateFailure.rollback }
                    print("FIXTURE_ROLLBACK version=0.1.0-beta.2 restored=true")
                    fflush(stdout)
                    NSApp.terminate(nil)
                    return
                }
                let other = NSRunningApplication.runningApplications(withBundleIdentifier: SoftwareRelease.bundleID)
                    .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
                let installed = try Data(contentsOf: root.appendingPathComponent("Contents/Info.plist"))
                let next =
                    try PropertyListSerialization.propertyList(from: installed, format: nil) as? [String: Any]
                guard next?["ReviewPlanReleaseVersion"] as? String == "0.1.0", !other.isEmpty else {
                    throw SoftwareUpdateFailure.launch
                }
                print("FIXTURE_SUCCESS version=0.1.0 relaunched=true sandbox=true")
            } catch { print("FIXTURE_ERROR \(error)") }
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }
}

@main struct Host {
    @MainActor static func main() {
        let delegate = FixtureDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
