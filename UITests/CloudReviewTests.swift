#if DEBUG && REVIEWPLAN_SYNC_UI
import AppKit
import XCTest

/// The target is launched with the isolated synthetic transport and a distinct
/// profile on every run. No production account, branch or library is opened.
final class CloudReviewTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = UUID().uuidString
    }

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            capture("review-failure")
            print(app.windows.firstMatch.debugDescription.prefix(36_000))
        }
        app.terminate()
    }

    private func capture(_ name: String) {
        guard app.windows.firstMatch.exists else { return }
        let photo = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func row(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func wait(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(item.waitForExistence(timeout: 12), "未出现 \(item)", file: file, line: line)
    }

    private func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = element(identifier)
        wait(item, file: file, line: line)
        if !item.isEnabled {
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: item)
            XCTAssertEqual(
                XCTWaiter.wait(for: [enabled], timeout: 8), .completed, identifier, file: file, line: line)
        }
        item.click()
    }

    private func start(_ page: String, fixture: String = "ready", dark: Bool = false, keyboard: Bool = false) {
        app.launchEnvironment["REVIEW_PLAN_CLOUD_FIXTURE"] = fixture
        if dark { app.launchEnvironment["REVIEW_PLAN_DARK"] = "1" }
        app.launch()
        if keyboard {
            wait(element("cloud.status.button"))
            app.typeKey("g", modifierFlags: [.command, .option])
        } else {
            tap("cloud.status.button")
        }
        tap("cloud.page." + page)
    }

    private func segment(_ title: String) {
        let button = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@", title, title)).firstMatch
        wait(button)
        button.click()
    }

    private func replace(_ identifier: String, _ text: String) {
        let field = element(identifier)
        wait(field)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
        field.typeKey(.tab, modifierFlags: [])
    }

    private func confirm(_ id: String, _ label: String) {
        if element(id).waitForExistence(timeout: 1) { element(id).click(); return }
        let button = app.buttons.matching(NSPredicate(format: "label == %@ OR title == %@", label, label))
        wait(button.firstMatch)
        let candidate = button.allElementsBoundByIndex.last(where: { $0.isHittable && $0.isEnabled })
        XCTAssertNotNil(candidate)
        candidate?.click()
    }

    func testConflictComparisonDeferralAndRetainedCopies() {
        start("conflicts", fixture: "conflict", dark: true)
        wait(element("cloud.conflict.localText"))
        wait(element("cloud.conflict.remoteText"))
        let a = element("cloud.conflict.localText").value as? String
        let b = element("cloud.conflict.remoteText").value as? String
        XCTAssertFalse(a?.isEmpty ?? true)
        XCTAssertNotEqual(a, b)
        capture("conflict-both-originals")
        tap("cloud.conflict.source")
        let source = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS '<!-- module '"),
            object: element("cloud.conflict.localText"))
        XCTAssertEqual(XCTWaiter.wait(for: [source], timeout: 5), .completed)
        capture("conflict-source")
        tap("cloud.conflict.source")
        segment("共同版本")
        wait(element("cloud.conflict.baseText"))
        segment("两份对照")
        tap("cloud.conflict.local")
        confirm("cloud.conflict.confirm", "保留本机")
        wait(element("cloud.conflict.chosen"))
        tap("cloud.conflict.defer")
        let first = row("cloud.conflict.row.")
        wait(first)
        first.click()
        tap("cloud.conflict.remote")
        confirm("cloud.conflict.confirm", "保留云端")
        wait(element("cloud.conflict.chosen"))
        tap("cloud.conflict.both")
        confirm("cloud.conflict.confirm", "保留两份")
        wait(element("cloud.conflict.chosen"))
        tap("cloud.conflict.sync")
        wait(element("cloud.conflict.empty"))
        segment("保留副本 1")
        wait(element("cloud.conflict.localText"))
        XCTAssertEqual(element("cloud.conflict.localText").value as? String, a)
        XCTAssertEqual(element("cloud.conflict.remoteText").value as? String, b)
        capture("conflict-retained-copies")
        tap("cloud.close")
    }

    private func claimFixture(preview: Bool) {
        start("inbox")
        let file = row("cloud.inbox.raw.")
        wait(file)
        file.click()
        if preview {
            tap("cloud.inbox.preview")
            wait(element("attachment-close"))
            capture("inbox-preview")
            tap("attachment-close")
        }
        tap("cloud.inbox.claim")
        confirm("cloud.inbox.claim.confirm", "确认领取")
        wait(element("cloud.inbox.name"))
        capture("inbox-claimed")
    }

    private func finishImport() {
        tap("cloud.inbox.targetConfirm")
        tap("cloud.inbox.promote")
        confirm("cloud.inbox.promote.confirm", "确认导入")
        wait(element("cloud.inbox.empty"))
        wait(element("cloud.inbox.notice"))
        capture("inbox-consumed")
        tap("cloud.close")
    }

    func testInboxPreviewRenameAndExistingLesson() {
        claimFixture(preview: true)
        replace("cloud.inbox.name", "Upload.txt")
        XCTAssertEqual(element("cloud.inbox.name").value as? String, "Upload.txt")
        tap("cloud.inbox.target")
        let lesson = row("cloud.inbox.lesson.")
        wait(lesson)
        lesson.click()
        finishImport()
    }

    func testFilteredOutTargetCannotBeConfirmed() {
        claimFixture(preview: false)
        tap("cloud.inbox.target")
        let selected = row("cloud.inbox.lesson.")
        wait(selected)
        selected.click()
        let confirm = element("cloud.inbox.targetConfirm")
        XCTAssertTrue(confirm.isEnabled)
        replace("cloud.inbox.targetFilter", "999928")
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(selected.waitForNonExistence(timeout: 5))
    }

    func testInboxNewCourse() {
        claimFixture(preview: false)
        tap("cloud.inbox.target")
        segment("新建课程")
        replace("cloud.inbox.courseName", "2026")
        replace("cloud.inbox.unitName", "01")
        replace("cloud.inbox.lessonName", "02")
        capture("inbox-new-destination")
        finishImport()
    }

    func testHistorySelectCompareAndRestoreForward() {
        start("history", keyboard: true)
        tap("cloud.history.inspect")
        let module = row("cloud.history.version.module/")
        wait(module)
        module.click()
        tap("cloud.history.compare")
        wait(element("cloud.history.remoteText"))
        wait(element("cloud.history.localText"))
        capture("history-compare")
        segment("变更清单")
        wait(element("cloud.history.paths"))
        capture("history-recovery-changes")
        tap("cloud.history.restore")
        confirm("cloud.history.restore.confirm", "确认恢复")
        let confirmation = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '所选内容已作为新修改提交'")).firstMatch
        wait(confirmation)
        capture("history-forward-restore")
        tap("cloud.close")
    }
}
#endif
