#if DEBUG && REVIEWPLAN_SYNC_UI
import AppKit
import XCTest

/// Real Mac controls, editor and disk libraries. Only the remote graph and
/// credentials are replaced by a deterministic process-local transport.
final class CloudConcurrencyTests: XCTestCase {
    private var app: XCUIApplication!
    private var editor: XCUIElement { find("native-editor") }
    private var edit: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'edit.'")).firstMatch
    }

    private func find(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = find(id)
        XCTAssertTrue(target.waitForExistence(timeout: 12), "Missing \(id)", file: file, line: line)
        target.click()
    }
    private func launch(_ mode: String) {
        app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launchEnvironment["REVIEW_PLAN_CLOUD_FIXTURE"] = mode
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = UUID().uuidString
        app.launchEnvironment["REVIEW_PLAN_DARK"] = "0"
        app.launch()
        XCTAssertTrue(find("cloud.status.button").waitForExistence(timeout: 15))
    }
    private func capture(_ name: String) {
        guard app.windows.firstMatch.exists else { return }
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func selectFile() {
        tap("示例课程")
        tap("示例课次")
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
    }
    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            capture("failure-concurrent")
            print(app.windows.firstMatch.debugDescription.prefix(16_000))
        }
        app?.terminate()
    }

    func testOneExplicitReviewAndVisibleSchedule() {
        launch("ready")
        selectFile()
        let review = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'review.'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.click()
        tap("review.result.good")
        XCTAssertTrue(find("review.result.good").waitForNonExistence(timeout: 8))
        review.click()
        XCTAssertTrue(find("review.next").waitForExistence(timeout: 8))
        let count = find("review.count")
        XCTAssertTrue((count.value as? String ?? count.label).contains("1"))
        capture("44-one-review")
        tap("review.close")
        tap("cloud.status.button")
        tap("cloud.sync.now")
        let synced = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '没有待传修改'")).firstMatch
        XCTAssertTrue(synced.waitForExistence(timeout: 10))
        tap("cloud.close")
        review.click()
        XCTAssertTrue(find("review.count").waitForExistence(timeout: 8))
        XCTAssertTrue((count.value as? String ?? count.label).contains("1"))
    }

    func testNativeMarkedTextSurvivesIncomingVersion() throws {
        launch("ime")
        selectFile()
        edit.click()
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("zhong")
        let state = find("editor.state")
        let composing = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS '正在输入'"), object: state)
        guard XCTWaiter.wait(for: [composing], timeout: 3) == .completed else {
            throw XCTSkip("Requires a Mac input method with marked text. No system input source is switched.")
        }
        let before = editor.value as? String
        XCTAssertTrue(find("editor.compare").waitForExistence(timeout: 12))
        XCTAssertEqual(editor.value as? String, before)
        XCTAssertFalse(find("editor.done").isEnabled)
        XCTAssertFalse(find("editor.compare").isEnabled)
        capture("40-marked-during-remote")
        app.typeKey(.return, modifierFlags: [])
        let compare = find("editor.compare")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: compare)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed)
        let after = editor.value as? String
        XCTAssertEqual(after, "zhong")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertNotEqual(editor.value as? String, after)
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(editor.value as? String, after)
        compare.click()
        XCTAssertTrue(find("editor.compare.save").waitForExistence(timeout: 6))
        let changed = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '另一台设备的课堂笔记'")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 6))
        capture("41-local-draft-comparison")
        tap("editor.compare.save")
        tap("editor.done")
        XCTAssertTrue(find("native-editor").waitForNonExistence(timeout: 6))
        XCTAssertTrue(
            app.textViews.matching(NSPredicate(format: "value CONTAINS 'zhong'")).firstMatch.waitForExistence(
                timeout: 6))
    }

    func testOfflineAndRetryPreserveTheQueue() {
        launch("offline")
        tap("cloud.status.button")
        tap("cloud.sync.now")
        let issue = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '网络已断开'")).firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 8))
        capture("42-offline")
        tap("cloud.queue")
        let record = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "value CONTAINS '1 个文件' OR label CONTAINS '1 个文件'")
        ).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 6))
        capture("43-offline-queue")
        app.typeKey(.escape, modifierFlags: [])
        tap("cloud.close")
        selectFile()
    }

    func testQuitCanBeCancelledAndReopeningKeepsTheOfflineQueue() {
        launch("offline")
        selectFile()
        edit.click()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("724015")
        tap("editor.done")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        app.typeKey("q", modifierFlags: .command)
        let local = app.buttons["保留在本机并退出"]
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        app.buttons["取消"].click()
        XCTAssertTrue(local.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS '724015'")).firstMatch.exists)
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        local.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 12))
        // Use the same isolated profile. Do not reseed the library or configure
        // a real account when returning to the original durable queue.
        app.launchEnvironment.removeValue(forKey: "REVIEW_PLAN_CLOUD_FIXTURE")
        app.launch()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS '724015'"))
            .firstMatch.waitForExistence(timeout: 12))
        tap("cloud.status.button")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS '项修改'"))
            .firstMatch.waitForExistence(timeout: 8))
        tap("cloud.close")
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["同步后退出"].isEnabled)
        local.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 12))
    }

    func testQuitTimeoutKeepsTheUnconfirmedBatch() {
        executionTimeAllowance = 140
        launch("quitDelay")
        app.typeKey("q", modifierFlags: .command)
        let send = app.buttons["同步后退出"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertTrue(send.isEnabled)
        let start = Date()
        send.click()
        let timeout = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS '等待已超过' OR label CONTAINS '等待已超过'")).firstMatch
        XCTAssertTrue(timeout.waitForExistence(timeout: 65))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 44)
        let local = app.buttons["保留在本机并退出"]
        local.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 12))
        app.launchEnvironment.removeValue(forKey: "REVIEW_PLAN_CLOUD_FIXTURE")
        app.launch()
        tap("cloud.status.button")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS '项修改'"))
            .firstMatch.waitForExistence(timeout: 8))
        tap("cloud.close")
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        XCTAssertFalse(send.isEnabled)
        local.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 12))
    }

    func testTwoWindowsAutomaticDeliveryAtActualDefaultIntervals() {
        executionTimeAllowance = 360
        launch("paired")
        selectFile()
        edit.click()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("527506")
        let saved = Date()
        tap("editor.done")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6))
        let pending = app.buttons.matching(NSPredicate(format: "label CONTAINS '等待同步'")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8))
        capture("44-saved-waiting")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.windows.element(boundBy: 1).waitForExistence(timeout: 10))
        let active = app.windows.firstMatch
        let course = active.descendants(matching: .any).matching(identifier: "示例课程").firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 10))
        course.click()
        let lesson = active.descendants(matching: .any).matching(identifier: "示例课次").firstMatch
        XCTAssertTrue(lesson.waitForExistence(timeout: 10))
        lesson.click()
        let readers = app.textViews.matching(NSPredicate(format: "value CONTAINS '527506'"))
        XCTAssertEqual(readers.count, 1, "Second private root must still have the previous checkpoint")
        let cloud = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !pending.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cloud], timeout: 140), .completed)
        let confirmed = Date()
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in readers.count == 2 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 255), .completed)
        let arrived = Date()
        print(
            "AUTOMATIC_UI saved=\(saved.ISO8601Format()) confirmed=\(confirmed.ISO8601Format()) arrived=\(arrived.ISO8601Format()) first_s=\(confirmed.timeIntervalSince(saved)) other_s=\(arrived.timeIntervalSince(saved)) physicalNetwork=false"
        )
        capture("45-poll-delivered")
    }
}
#endif
