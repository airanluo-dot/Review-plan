import AppKit
import XCTest

final class CloudWorkspaceTests: XCTestCase {
    private var app: XCUIApplication!
    private let profile = UUID().uuidString

    override func tearDownWithError() throws {
        if let app, (testRun?.failureCount ?? 0) > 0 {
            capture("failure-cloud")
            print(app.windows.firstMatch.debugDescription.prefix(22_000))
        }
        app?.terminate()
    }

    private func launch(_ mode: String? = nil, dark: Bool = false) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = profile
        app.launchEnvironment["REVIEW_PLAN_CLOUD_FIXTURE"] = mode
        app.launchEnvironment["REVIEW_PLAN_DARK"] = dark ? "1" : "0"
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launch()
    }

    private func capture(_ name: String) {
        guard app.windows.firstMatch.exists else { return }
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func find(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: name).firstMatch
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let object = find(name)
        XCTAssertTrue(object.waitForExistence(timeout: 12), "Missing \(name)", file: file, line: line)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: object)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 6), .completed, name, file: file, line: line)
        object.click()
        app.verifyWelcomeAction(name)
    }

    private func awaitText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let found = app.staticTexts.matching(
            NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)
        ).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 10), "Missing \(text)", file: file, line: line)
    }

    func testWithoutServerAndKeyboardSettings() {
        launch()
        XCTAssertTrue(find("welcome.cloud").waitForExistence(timeout: 8))
        app.typeKey("g", modifierFlags: [.command, .option])
        tap("cloud.page.connect")
        XCTAssertTrue(find("cloud.account.signin").waitForExistence(timeout: 8))
        XCTAssertFalse(find("cloud.account.service").exists)
        tap("cloud.account.advanced")
        tap("cloud.account.custom")
        tap("cloud.account.service")
        XCTAssertFalse(find("cloud.account.save").isEnabled)
        capture("30-cloud-config")
        tap("cloud.page.locations")
        tap("cloud.location.new")
        let name = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "资料库名称")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("7128")
        tap("cloud.location.confirmNew")
        XCTAssertTrue(find("cloud.go.connect").waitForExistence(timeout: 8))
        tap("cloud.page.downloads")
        tap("cloud.download.automatic")
        capture("31-cloud-limits")
        tap("cloud.close")
        app.typeKey("g", modifierFlags: [.command, .option])
        XCTAssertTrue(find("cloud.current.status").waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(find("cloud.close").waitForNonExistence(timeout: 5))
    }

    func testAccountSettingsSceneFromApplicationMenu() {
        launch()
        XCTAssertTrue(find("welcome.cloud").waitForExistence(timeout: 8))
        app.menuBars.menuBarItems["ReviewPlan Tests"].click()
        XCTAssertTrue(app.menuItems["检查软件更新"].exists)
        captureOpenMenu(app, "ReviewPlan Tests", "32-menu-update")
        app.menuItems["设置…"].click()
        XCTAssertTrue(find("cloud.account.signin").waitForExistence(timeout: 10))
        XCTAssertFalse(find("cloud.account.service").exists)
        tap("cloud.account.advanced")
        tap("cloud.account.custom")
        XCTAssertTrue(find("cloud.account.service").waitForExistence(timeout: 10))
        XCTAssertFalse(find("cloud.account.save").isEnabled)
        capture("32-cloud-settings")
    }

    #if DEBUG && REVIEWPLAN_SYNC_UI
    func testKeyboardSyncAndAccessibleStatus() {
        launch("ready")
        XCTAssertTrue(find("cloud.status.button").waitForExistence(timeout: 12))
        app.typeKey("r", modifierFlags: [.command, .shift])
        app.typeKey("g", modifierFlags: [.command, .option])
        awaitText("已核对 GitHub 和本机版本")
        let state = find("cloud.current.status")
        XCTAssertTrue(state.waitForExistence(timeout: 6))
        XCTAssertTrue((state.value as? String ?? state.label).contains("已同步"))
        XCTAssertTrue(find("cloud.sync.now").isEnabled)
        capture("46-keyboard-sync")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(find("cloud.close").waitForNonExistence(timeout: 6))
    }

    func testUserSignedInButApplicationNotInstalled() {
        launch("uninstalled")
        tap("welcome.cloud")
        tap("cloud.discover")
        awaitText("尚未安装 GitHub App")
        XCTAssertFalse(find("cloud.repo.42").exists)
        XCTAssertFalse(find("cloud.confirm").exists)
        capture("40-no-installation")
        tap("cloud.directory.permissions")
        XCTAssertTrue(find("cloud.account.advanced").waitForExistence(timeout: 8))
        XCTAssertFalse(find("cloud.account.service").exists)
    }

    func testUserSignedInButRepositoryNotSelected() {
        launch("unselected")
        tap("welcome.cloud")
        tap("cloud.discover")
        awaitText("尚未授权可读取的仓库")
        XCTAssertTrue(find("cloud.directory.permissions").exists)
        XCTAssertFalse(find("cloud.preview").exists)
        capture("41-no-repository")
    }

    func testDuplicateVaultIdentityNeedsItsOwnConfirmation() {
        launch("fork")
        tap("welcome.cloud")
        tap("cloud.discover")
        tap("cloud.repo.42")
        tap("cloud.preview")
        XCTAssertTrue(find("cloud.confirm.duplicate").waitForExistence(timeout: 8))
        XCTAssertFalse(find("cloud.confirm").isEnabled)
        capture("42-duplicate-vault")
        tap("cloud.confirm.duplicate")
        tap("cloud.confirm")
        awaitText("已同步")
        awaitText("student/review")
    }

    func testPublicContentConnectionRequiresConfirmation() {
        launch("public")
        tap("welcome.cloud")
        tap("cloud.discover")
        tap("cloud.repo.42")
        awaitText("公开仓库不上传任何私人学习记录")
        tap("cloud.preview")
        XCTAssertTrue(find("cloud.confirm.public").waitForExistence(timeout: 8))
        XCTAssertFalse(find("cloud.confirm").isEnabled)
        capture("43-public-warning")
        tap("cloud.confirm.public")
        tap("cloud.confirm")
        awaitText("已同步")
        awaitText("公开")
    }

    func testResumeUnknownPrivateRepositoryCreation() {
        launch("creationLost")
        tap("welcome.cloud")
        awaitText("创建结果待核对")
        capture("44-recover-creation")
        tap("cloud.create.resume")
        awaitText("已创建")
        tap("cloud.preview")
        tap("cloud.confirm")
        awaitText("已同步")
        awaitText("resume-course")
    }

    func testDraftSurvivesReselectionRefreshBranchCheckAndReturningFromPreview() throws {
        launch("connect")
        tap("welcome.cloud")
        tap("cloud.discover")
        tap("cloud.repo.42")
        let toggles = ["progress", "boards", "times", "automatic", "offline"].map { "cloud.scope." + $0 }
        func choices() throws -> [String] {
            try toggles.map { id in
                let control = find(id)
                XCTAssertTrue(control.waitForExistence(timeout: 8))
                let value = try XCTUnwrap(control.value)
                return String(describing: value)
            }
        }
        let initial = try choices()
        for toggle in toggles {
            let control = find(toggle)
            let preview = find("cloud.preview")
            if control.frame.maxY >= preview.frame.minY - 8 {
                find("cloud.branch").scroll(byDeltaX: 0, deltaY: -250)
            }
            XCTAssertLessThan(control.frame.maxY, preview.frame.minY, toggle)
            tap(toggle)
        }
        let manual = try choices()
        for (old, new) in zip(initial, manual) { XCTAssertNotEqual(old, new) }
        tap("cloud.repo.42")
        XCTAssertEqual(try choices(), manual)
        let field = find("cloud.branch")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("lessons-only")
        XCTAssertTrue(find("cloud.scope.disabled").waitForExistence(timeout: 10))
        XCTAssertFalse(find("cloud.scope.progress").exists)
        tap("cloud.preview")
        awaitText("当前分支的清单禁止共享私人学习记录")
        let visible = find("cloud.preview.scope")
        XCTAssertFalse((visible.value as? String ?? visible.label).contains("备注"))
        tap("cloud.preview.back")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("missing")
        awaitText("找不到仓库")
        XCTAssertFalse(find("cloud.preview").isEnabled)
        tap("cloud.discover")
        tap("cloud.repo.42")
        XCTAssertEqual(field.value as? String, "missing")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("main")
        XCTAssertEqual(try choices(), manual)
        tap("cloud.preview")
        XCTAssertTrue(find("cloud.preview.scope").waitForExistence(timeout: 10))
        XCTAssertTrue(find("cloud.preview.privateCount").exists)
        tap("cloud.preview.back")
        XCTAssertEqual(try choices(), manual)
    }

    func testNativeFirstConnectionPauseRetryAndDisconnect() {
        launch("connect")
        tap("welcome.cloud")
        tap("cloud.discover")
        tap("cloud.repo.42")
        tap("cloud.preview")
        XCTAssertTrue(find("cloud.confirm").waitForExistence(timeout: 10))
        capture("33-cloud-preview")
        tap("cloud.confirm")
        awaitText("已同步")
        capture("34-cloud-overview")
        tap("cloud.pause")
        tap("cloud.resume")
        awaitText("已同步")
        tap("cloud.sync.now")
        awaitText("已核对 GitHub")
        tap("cloud.queue")
        awaitText("同步队列")
        app.typeKey(.escape, modifierFlags: [])
        tap("cloud.disconnect")
        tap("保留本机资料并断开")
        awaitText("已断开连接")
        tap("cloud.close")
        XCTAssertTrue(find("示例课程").waitForExistence(timeout: 10))
    }

    func testNativeCreatePrivateVault() {
        launch("create")
        tap("welcome.cloud")
        tap("新建仓库")
        let name = find("cloud.create.name")
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.click()
        name.typeText("1738")
        name.typeKey(.tab, modifierFlags: [])
        tap("cloud.create")
        awaitText("已创建")
        tap("cloud.preview")
        tap("cloud.confirm")
        awaitText("已同步")
        awaitText("私有")
    }

    func testRemoteOnlyDownloadsAndReopensOriginalInDarkMode() {
        launch("ready", dark: true)
        tap("cloud.status.button")
        tap("cloud.page.assets")
        awaitText("尚未下载")
        capture("35-cloud-offline")
        let download = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '下载 示例课程'")).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        download.click()
        awaitText("可在本机打开")
        tap("cloud.close")
        tap("示例课程")
        tap("示例课次")
        tap("attachments")
        tap("示例原件.txt")
        XCTAssertTrue(find("attachment-close").waitForExistence(timeout: 7))
        capture("36-cloud-original")
        tap("attachment-close")
    }
    #endif
}
