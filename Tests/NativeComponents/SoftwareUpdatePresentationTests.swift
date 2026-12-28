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
        let updater = SoftwareUpdater(defaults: defaults, version: SoftwareVersion("0.1.0"))
        #expect(updater.preferences == .init(checks: true, downloads: true, idleInstallation: false))
        #expect(updater.action == "检查更新" && !updater.pending)
        updater.start()
        #expect(!updater.busy)
        for dark in [false, true] {
            let name = dark ? "software-update-dark" : "software-update-light"
            _ = try await host.render(
                SoftwareUpdateSettings(updater: updater), width: 580, height: 510,
                dark: dark, title: name)
            // Vision sometimes recognizes 查 as the traditional variant 査.
            // The model's exact action string is checked above.
            let text = try await host.text(name).replacingOccurrences(of: "检査", with: "检查")
            for label in ["更新渠道", "正式版", "Beta", "自动检查", "后台下载", "闲时安装", "检查更新"] {
                #expect(text.contains(label), "Missing \(label) in \(text)")
            }
            #expect(!text.contains("更新并重新打开"))
            #expect(!text.contains("只接收正式版") && !text.contains("软件更新来自"))
        }
        #expect(updater.selection == .stable)
        updater.selectChannel(.beta)
        #expect(updater.selection == .beta)
        _ = try await host.render(
            SoftwareUpdateSettings(updater: updater),
            width: 590, height: 460, dark: true, title: "software-update-beta")
        let betaText = try await host.text("software-update-beta")
        #expect(betaText.contains("Beta") && !betaText.contains("接收正式版") && !betaText.contains("开关仅影响"))
        #expect(SoftwareUpdater(defaults: defaults).selection == .beta)
        updater.selectChannel(.stable)
        #expect(SoftwareUpdater(defaults: defaults).selection == .stable)
        let prerelease = SoftwareUpdater(defaults: defaults, version: SoftwareVersion("0.1.1-beta.1"))
        #expect(prerelease.selection == .stable)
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
        let updater = SoftwareUpdater(defaults: defaults, version: SoftwareVersion("0.1.0"))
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
