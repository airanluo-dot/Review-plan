import AppKit
import Foundation
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func githubIsReadyWithoutServerFieldsAndUsesTheBrowserCode() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let direct = try #require(CloudAuthConfiguration.load())
        #expect(direct.usesDeviceFlow && !direct.eventsEnabled)
        #expect(direct.installationURL.absoluteString == "https://github.com/apps/reviewplan/installations/new")
        for dark in [false, true] {
            let title = dark ? "github-account-dark" : "github-account"
            _ = try await host.render(
                CloudAccountSettings { _ in }, width: 590, height: 410, dark: dark, title: title)
            let text = try await host.text(title)
            #expect(text.contains("登录GitHub") && text.contains("高级设置"))
            #expect(!text.contains("服务地址") && !text.contains("客户端ID") && !text.contains("应用标识"))
            #expect(!text.contains("接收GitHub更新提示"))
        }
        let prompt = CloudDevicePrompt(userCode: "DEMO-0000", expiresAt: Date().addingTimeInterval(480))
        _ = try await host.render(
            DeviceAuthorizationView(prompt: prompt).padding(24),
            width: 558, height: 180, dark: true, title: "github-device-code-example")
        let form = try await host.text("github-device-code-example")
        #expect(form.contains("GitHub") && form.contains("设备码") && form.contains("复制代码"))
        #expect(!form.contains("服务地址"))
    }
}
