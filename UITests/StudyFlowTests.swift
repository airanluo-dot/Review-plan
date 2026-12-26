import AppKit
import XCTest

final class StudyFlowTests: XCTestCase {
    private var app: XCUIApplication!
    private let profile = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = profile
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
    }

    override func tearDownWithError() throws {
        if testRun?.hasSucceeded == false {
            capture("failure")
            print(app.debugDescription.prefix(9000))
        }
        app.terminate()
    }

    private func capture(_ name: String) {
        let screenshot = app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : app.screenshot()
        let file = XCTAttachment(screenshot: screenshot)
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }

    private func element(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: name).firstMatch
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = element(name)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "Missing \(name)", file: file, line: line)
        item.click()
    }

    func testStudyAndResume() {
        XCTAssertTrue(element("welcome.example").waitForExistence(timeout: 10))
        capture("01-welcome")
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        capture("02-vocabulary")
        app.typeKey("k", modifierFlags: .command)
        tap("note")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.click()
        editor.typeText("Recall twice")
        capture("03-note")
        tap("editor.done")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 10))
        capture("04-reopen")
        let search = element("search")
        search.click()
        search.typeText("tram")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'tram'")).firstMatch.waitForExistence(timeout: 5))
        search.typeKey(.return, modifierFlags: [])
        capture("05-search")
        app.typeKey("b", modifierFlags: [.command,.option])
        XCTAssertTrue(element("canvas.surface").waitForExistence(timeout: 6))
        capture("06-board")
    }

    func testIndependentCourseUpdate() {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Editorial")
        func importVersion(_ name: String) {
            let location = folder.appendingPathComponent(name).path
            app.typeKey("g", modifierFlags: [.command, .shift])
            Thread.sleep(forTimeInterval: 0.5)
            app.typeText(location)
            Thread.sleep(forTimeInterval: 0.6)
            app.typeKey(.return, modifierFlags: [])
            Thread.sleep(forTimeInterval: 0.5)
            app.typeKey(.return, modifierFlags: [])
            tap("update.apply")
        }
        tap("welcome.import")
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 4) || app.sheets.firstMatch.exists || app.windows.count > 1)
        importVersion("v1")
        tap("天文英语")
        tap("流星")
        app.typeKey("k", modifierFlags: .command)
        tap("note")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeText("Look up tonight")
        tap("editor.done")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 6))
        capture("11-independent-first")
        app.typeKey("i", modifierFlags: [.command,.shift])
        Thread.sleep(forTimeInterval: 1)
        importVersion("v2")
        XCTAssertTrue(element("流星与星座").waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 10))
        XCTAssertTrue(element("流星与星座").exists)
        capture("12-independent-resume")
    }
}
