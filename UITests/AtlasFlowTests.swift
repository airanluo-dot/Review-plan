import AppKit
import XCTest

/// Every test opens a private, new example profile. No real library is opened.
final class AtlasFlowTests: XCTestCase {
    private var app: XCUIApplication!
    private let word = "module:94D6CFE4-F504-4A6D-8F19-224680A25DC1"
    private let roots = "lesson:18E29A53-44DB-42B5-83D3-DEC351471C6F"
    private let pdf = "asset:18E29A53-44DB-42B5-83D3-DEC351471C6F/附件/讲义.pdf"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = UUID().uuidString
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
    }

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            capture("failure-atlas")
            print(app.debugDescription.prefix(15000))
        }
        app.terminate()
    }

    private func launch(dark: Bool = false) {
        if dark { app.launchEnvironment["REVIEW_PLAN_DARK"] = "1" }
        app.launch()
        tap("welcome.example")
    }

    private func element(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: name).firstMatch
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = element(name)
        XCTAssertTrue(target.waitForExistence(timeout: 8), "Missing \(name)", file: file, line: line)
        target.click()
    }

    private func capture(_ name: String) {
        let shot = app.windows.firstMatch.screenshot()
        let file = XCTAttachment(screenshot: shot)
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }

    func testWorldTreeAndOpeningFiles() {
        launch()
        tap("library.tree")
        let marker = element("atlas.node." + word)
        XCTAssertTrue(marker.waitForExistence(timeout: 8))
        capture("80-world-tree")
        let width = marker.frame.width
        tap("atlas.zoomIn")
        XCTAssertGreaterThan(marker.frame.width, width)
        capture("81-tree-zoom")
        tap("atlas.fit")
        tap("atlas.node." + roots)
        tap("atlas.fold")
        XCTAssertTrue(element("atlas.node." + pdf).waitForNonExistence(timeout: 5))
        capture("82-tree-folded")
        tap("atlas.unfold")
        tap("atlas.node." + pdf)
        tap("atlas.open")
        XCTAssertTrue(element("pdf-next").waitForExistence(timeout: 6))
        tap("attachment-close")
        tap("atlas.node." + word)
        tap("atlas.open")
        XCTAssertTrue(element("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55").waitForExistence(timeout: 5))
        XCTAssertFalse(element("atlas.surface").exists)
    }

    func testTimelineContinuousScaleAndOrder() {
        launch()
        tap("library.timeline")
        let event = element("atlas.node." + word)
        XCTAssertTrue(event.waitForExistence(timeout: 8))
        let startY = event.frame.midY
        capture("83-super-timeline")
        tap("atlas.reverse")
        XCTAssertGreaterThan(event.frame.midY, startY)
        capture("84-reverse-timeline")
        tap("atlas.reverse")
        tap("atlas.node." + word)
        tap("atlas.lengthen")
        tap("atlas.lengthen")
        capture("85-time-stretch")
        tap("atlas.compact")
        tap("atlas.date")
        capture("86-event-time")
        tap("atlas.dateSave")
        XCTAssertTrue(element("atlas.date").waitForExistence(timeout: 5))
        tap("atlas.date")
        tap("atlas.dateReset")
        tap("atlas.fit")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element("atlas.node." + roots).waitForExistence(timeout: 6))
    }

    func testSearchAndRestoreMap() {
        launch(dark: true)
        tap("library.tree")
        XCTAssertTrue(element("atlas.node." + word).waitForExistence(timeout: 8))
        capture("87-dark-tree")
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields.firstMatch
        search.click()
        search.typeText("tram")
        XCTAssertTrue(element("atlas.nextMatch").waitForExistence(timeout: 5))
        search.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("atlas.selection").waitForExistence(timeout: 5))
        capture("88-atlas-search")
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(element("atlas.reverse").waitForExistence(timeout: 6))
        tap("atlas.fit")
        capture("89-dark-timeline")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("atlas.reverse").waitForExistence(timeout: 8))
        tap("atlas.back")
        XCTAssertTrue(element("library.tree").waitForExistence(timeout: 6))
    }
}
