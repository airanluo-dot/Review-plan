// A disposable sandbox host exercises the actual AppDelegate terminate-later
// path. It has no user documents, registered libraries or authorization.
import AppKit
import Foundation
import StudyStore

@main struct UpdateFlowHost {
    @MainActor static func main() {
        let delegate = AppDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        let model = SoftwareUpdater.shared
        let mode = Bundle.main.object(forInfoDictionaryKey: "FixtureMode") as? String ?? ""
        let idle = mode == "idle-flow"
        guard Bundle.main.bundleIdentifier?.contains(".UpdateProbe") == true else { exit(6) }
        // An independent watchdog also catches a blocked main dispatch queue.
        DispatchQueue.global().asyncAfter(deadline: .now() + (idle ? 425 : 55)) { exit(9) }
        if CommandLine.arguments.contains("--reviewplan-upgrade-from") {
            Task { @MainActor in
                await AppDelegate.awaitPreviousInstance()
                try? await Task.sleep(for: .seconds(2))
                // Only this synthetic replacement exits without user action.
                exit(0)
            }
        } else {
            let session = Session()
            AppDelegate.windows.add(session)
            model.setPreferences(UpdatePreferences(checks: true, downloads: idle, idleInstallation: idle))
            if !idle { model.selectChannel(.beta) }
            let start = Date()
            let expected = mode == "beta-flow" ? "0.1.2-beta.10" : "0.1.2"
            let ready = "FLOW_READY expected=\(expected) idle=\(idle)"
            print("FLOW_INIT \(model.version?.description ?? "-") selection=\(model.selection.rawValue)");
            fflush(stdout)
            let token = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { _ in
                let other = NSRunningApplication.runningApplications(withBundleIdentifier: SoftwareRelease.bundleID)
                    .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
                let elapsed = Date().timeIntervalSince(start)
                if other && (!idle || elapsed >= 300) {
                    print("FLOW_RESTART running=true elapsed=\(elapsed)")
                }
                fflush(stdout)
            }
            Task { @MainActor in
                var prepared = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    if model.state == .failed || model.issue != nil {
                        print("FLOW_ERROR \(model.issue ?? "unknown")"); fflush(stdout); exit(12)
                    }
                    if !prepared && !model.busy && (idle ? model.ready : model.state == .available) {
                        guard model.action == "立即更新", model.pending,
                            model.release?.version.description == expected,
                            !model.occupied, (!idle || !NSApp.isActive)
                        else { exit(14) }
                        prepared = true
                        print(ready); fflush(stdout)
                        if !idle { model.primaryAction() }
                    }
                    withExtendedLifetime((session, token)) {}
                }
            }
        }
        withExtendedLifetime(delegate) { app.run() }
    }
}
