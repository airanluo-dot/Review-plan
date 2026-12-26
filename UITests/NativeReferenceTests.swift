import AppKit
import XCTest

/// Optional observation on a disposable GitHub-hosted Mac, never on a developer's profile.
/// No sign-in, consent dialogs, system-setting changes or personal documents.
final class NativeReferenceTests: XCTestCase {
    /// Only run on an isolated hosted Mac, with the read-only image mounted.
    /// The installed copy lives in a disposable Applications directory.
    @MainActor func testInstalledRelease() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["REVIEWPLAN_VOLUME"], let app = env["REVIEWPLAN_APP"],
            NSUserName() == "runner", #filePath.hasPrefix("/Users/runner/work/"),
            source.hasPrefix("/Volumes/ReviewPlan"), app.hasSuffix("/Applications/ReviewPlan.app")
        else { return XCTFail("Missing isolated installer paths") }
        func capture(_ window: XCUIElement, _ name: String) {
            let shot = XCTAttachment(screenshot: window.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let volume = URL(fileURLWithPath: source, isDirectory: true)
        let application = URL(fileURLWithPath: app, isDirectory: true)
        // Bundle ID lookup can select Xcode's build product. Launch and
        // inspect the exact copy made from the mounted image instead.
        let installed = XCUIApplication(url: application)
        installed.launch()
        defer { installed.terminate() }
        let instances = NSRunningApplication.runningApplications(
            withBundleIdentifier: "io.github.airanluo-dot.ReviewPlan")
        let copy = instances.first {
            $0.bundleURL?.resolvingSymlinksInPath().path == application.resolvingSymlinksInPath().path
        }
        XCTAssertNotNil(copy, "The installed copy must own the running process")
        let startup = installed.windows.firstMatch
        guard startup.waitForExistence(timeout: 12) else { return XCTFail("Missing installed ReviewPlan window") }
        capture(startup, "02-ReviewPlan-First-Launch")
        XCTAssertTrue(installed.staticTexts["ReviewPlan"].waitForExistence(timeout: 6))
        _ =
            NSWorkspace.shared.icon(forFile: volume.appendingPathComponent("ReviewPlan.app").path)
            .tiffRepresentation
        XCTAssertTrue(NSWorkspace.shared.open(volume))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        let installer = finder.windows[volume.lastPathComponent].firstMatch
        guard installer.waitForExistence(timeout: 12) else {
            return XCTFail("Finder could not open the installer volume")
        }
        try await Task.sleep(for: .seconds(3))
        capture(installer, "01-ReviewPlan-Installer")
        XCTAssertEqual(installer.frame.width, 640, accuracy: 16)
    }

    @MainActor func testReferenceApplications() async throws {
        guard ProcessInfo.processInfo.environment["REVIEW_PLAN_OBSERVE_NATIVE"] == "1",
            NSUserName() == "runner", #filePath.hasPrefix("/Users/runner/work/")
        else { throw XCTSkip("Reference observations require a disposable hosted macOS runner.") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Study handouts \(UUID())")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Starter/数学/复数/复数根/附件/讲义.pdf")
        let pdf = folder.appendingPathComponent("Complex roots.pdf")
        try fm.copyItem(at: fixture, to: pdf)
        try Data("Fictional study material".utf8).write(to: folder.appendingPathComponent("Notes.txt"))
        let workspace = NSWorkspace.shared
        func settle() async throws { try await Task.sleep(for: .milliseconds(1200)) }
        @MainActor func capture(_ app: XCUIApplication, _ name: String) {
            let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        @MainActor func observe(_ id: String, _ name: String) async throws -> XCUIApplication? {
            guard let url = workspace.urlForApplication(withBundleIdentifier: id) else {
                print("REFERENCE \(id) unavailable")
                return nil
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            guard let running = try? await workspace.openApplication(at: url, configuration: configuration) else {
                print("REFERENCE \(id) could not start")
                return nil
            }
            try await settle()
            guard running.isActive else {
                print("REFERENCE \(id) did not become active")
                return nil
            }
            let app = XCUIApplication(bundleIdentifier: id)
            if id == "com.apple.freeform", !app.windows.firstMatch.waitForExistence(timeout: 3), running.isActive {
                app.typeKey("n", modifierFlags: .command)
                try await settle()
            }
            guard app.windows.firstMatch.waitForExistence(timeout: 4) else {
                print("REFERENCE \(id) no available window")
                return nil
            }
            capture(app, name)
            return app
        }
        workspace.activateFileViewerSelecting([pdf])
        try await settle()
        if let finder = try await observe("com.apple.finder", "81-finder") {
            if fm.fileExists(atPath: pdf.path) {
                finder.typeKey("2", modifierFlags: .command)
                try await settle()
                capture(finder, "82-finder-list")
                finder.typeKey(.space, modifierFlags: [])
                try await settle()
                capture(finder, "83-finder-quicklook")
                finder.typeKey(.escape, modifierFlags: [])
            }
        }
        if let previewURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
            _ = try? await workspace.open([pdf], withApplicationAt: previewURL, configuration: .init())
            try await settle()
            if let preview = try await observe("com.apple.Preview", "84-preview") {
                if fm.fileExists(atPath: pdf.path) {
                    preview.typeKey("2", modifierFlags: [.command, .option])
                    preview.typeKey(.pageDown, modifierFlags: [])
                    try await settle()
                    capture(preview, "85-preview-page")
                }
            }
        }
        for (bundle, label) in [
            ("com.apple.Notes", "86-notes"), ("com.apple.freeform", "87-freeform"),
            ("com.apple.iBooksX", "88-books"),
        ] {
            if let other = try await observe(bundle, label), bundle == "com.apple.Notes",
                other.staticTexts["Welcome to Notes"].exists, other.buttons["Continue"].exists
            {
                other.buttons["Continue"].click()
                try await settle()
                capture(other, "89-notes-workspace")
            }
        }
    }
}
