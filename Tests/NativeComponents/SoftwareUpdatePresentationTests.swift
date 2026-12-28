import AppKit
import Foundation
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func updateAutomationUsesOnlyThreeSettings() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let suite = "ReviewPlan.Tests.SoftwareUpdate.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = SoftwareUpdater(defaults: defaults)
        #expect(updater.preferences == .init(checks: true, downloads: true, idleInstallation: false))
        #expect(updater.action == "检查更新" && !updater.pending)
        updater.start()
        #expect(!updater.busy)
        for dark in [false, true] {
            let name = dark ? "software-update-dark" : "software-update-light"
            _ = try await host.render(
                SoftwareUpdateSettings(updater: updater), width: 580, height: 510,
                dark: dark, title: name)
            let text = try await host.text(name)
            for label in ["自动检查", "后台下载", "闲时安装", "检查更新"] {
                #expect(text.contains(label), "Missing \(label) in \(text)")
            }
            #expect(!text.contains("更新并重新打开"))
        }
        var prefs = updater.preferences
        prefs.setIdle(true)
        updater.setPreferences(prefs)
        #expect(SoftwareUpdater(defaults: defaults).preferences.idleInstallation)
        prefs.setDownloads(false)
        #expect(prefs.checks && !prefs.idleInstallation)
        prefs.setIdle(true)
        #expect(!prefs.idleInstallation)
        prefs.setChecks(false)
        prefs.setDownloads(true)
        #expect(!prefs.downloads)
        updater.setPreferences(prefs)
        #expect(
            SoftwareUpdater(defaults: defaults).preferences
                == .init(
                    checks: false, downloads: false, idleInstallation: false))
        #expect(UpdatePreferences(checks: false, downloads: true, idleInstallation: true).normalized == prefs)
    }

    @Test func updateServerCooldownSurvivesReopeningAndManualRetry() throws {
        let suite = "ReviewPlan.Tests.SoftwareUpdate.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(
            Date().addingTimeInterval(120),
            forKey: "ReviewPlan." + LibraryLocation.profile + ".SoftwareUpdate.serverLimit")
        let updater = SoftwareUpdater(defaults: defaults)
        updater.check(automatic: true)
        #expect(!updater.busy && updater.issue == nil)
        updater.primaryAction()
        #expect(!updater.busy && updater.issue?.contains("限流") == true)
    }

    @Test func updateTimingHonorsForegroundBusyAndCooldown() {
        let now = Date(timeIntervalSince1970: 100_000)
        let on = UpdatePreferences(checks: true, downloads: true, idleInstallation: true)
        let idle = now.addingTimeInterval(-300)
        #expect(UpdateTiming.canInstall(on, inactive: idle, now: now, ready: true, occupied: false))
        #expect(!UpdateTiming.canInstall(.init(), inactive: idle, now: now, ready: true, occupied: false))
        #expect(!UpdateTiming.canInstall(on, inactive: nil, now: now, ready: true, occupied: false))
        #expect(
            !UpdateTiming.canInstall(
                on, inactive: idle.addingTimeInterval(1), now: now, ready: true, occupied: false))
        #expect(!UpdateTiming.canInstall(on, inactive: idle, now: now, ready: true, occupied: true))
        #expect(!UpdateTiming.canInstall(on, inactive: idle, now: now, ready: false, occupied: false))
        #expect(!UpdateTiming.shouldCheck(nil, retry: now.addingTimeInterval(1), now: now))
        #expect(!UpdateTiming.shouldCheck(now.addingTimeInterval(-43_199), retry: nil, now: now))
        #expect(UpdateTiming.shouldCheck(now.addingTimeInterval(-43_200), retry: nil, now: now))
        #expect(UpdateTiming.shouldCheck(now.addingTimeInterval(1), retry: nil, now: now))
    }
}
