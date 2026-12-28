import AppKit
import XCTest

/// Uses a unique local profile. The second case needs an explicit test-runner
/// opt-in. No default UI test in this suite sends a request to the internet.
final class CloudDownloadTests: XCTestCase {
    private var app: XCUIApplication!
    private let profile = UUID().uuidString

    override func tearDownWithError() throws {
        if let app, (testRun?.failureCount ?? 0) > 0, app.windows.firstMatch.exists {
            capture("downloads-failure")
        }
        app?.terminate()
    }

    private func launch() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = profile
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 12))
        if !element("welcome.cloud").waitForExistence(timeout: 2) {
            XCTAssertTrue(element("cloud.status.button").waitForExistence(timeout: 10))
        }
        app.typeKey("j", modifierFlags: [.command, .option])
        XCTAssertTrue(element("cloud.download.link").waitForExistence(timeout: 12))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func click(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let control = element(id)
        XCTAssertTrue(control.waitForExistence(timeout: 12), "Missing \(id)", file: file, line: line)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 6), .completed, id, file: file, line: line)
        control.click()
    }

    private func type(_ literal: String, in id: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 10), id, file: file, line: line)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        app.typeStudyLiteral(literal, in: field, file: file, line: line)
        field.typeKey(.tab, modifierFlags: [])
        let committed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", literal), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [committed], timeout: 6), .completed, id, file: file, line: line)
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testShortcutRejectsUnsafeInputAndCancelClearsInput() {
        launch()
        click("cloud.download.link")
        XCTAssertTrue(element("cloud.download.url").waitForExistence(timeout: 8))
        XCTAssertFalse(element("cloud.download.start").isEnabled)
        // Decimal loopback is deliberately an invalid public HTTPS input.
        // This exact literal is independent of the current IME's punctuation.
        // The parser suite also probes https://127.0.0.1 and IPv6 forms.
        type("2130706433", in: "cloud.download.url")
        click("cloud.download.start")
        XCTAssertTrue(element("cloud.download.error").waitForExistence(timeout: 5))
        XCTAssertFalse(element("open-panel").exists)
        XCTAssertFalse(element("cloud.download.reveal").exists)
        capture("37-download-rejected")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("cloud.download.url").waitForNonExistence(timeout: 8))
        click("cloud.download.link")
        XCTAssertTrue(element("cloud.download.url").waitForExistence(timeout: 8))
        XCTAssertFalse(element("cloud.download.start").isEnabled)
        click("cloud.download.close")
        XCTAssertTrue(element("cloud.download.url").waitForNonExistence(timeout: 8))
        XCTAssertFalse(element("cloud.download.clear").isEnabled)
        click("cloud.close")
    }

    func testExplicitPublicFileDownloadAndPersistentHistory() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            environment["REVIEWPLAN_PUBLIC_LINK_UI"] == "1" && environment["CI"] == nil,
            "Only run by explicit opt-in on an unlocked test Mac with network access.")
        launch()
        let directory = app.testPanelFolder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("sample.json")
        click("cloud.download.link")
        type("https://8.8.8.8/resolve?name=example.org&type=A", in: "cloud.download.url")
        type("sample.json", in: "cloud.download.name")
        click("cloud.download.destination")
        app.chooseReviewPlanFolder(directory)
        click("cloud.download.start")
        XCTAssertTrue(element("cloud.download.url").waitForNonExistence(timeout: 8))
        XCTAssertTrue(element("cloud.download.reveal").waitForExistence(timeout: 55))
        let bytes = try Data(contentsOf: output)
        let response = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(response["Status"] as? Int, 0)
        XCTAssertNotNil(try output.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        capture("38-download-quarantined")
        click("cloud.close")
        app.terminate()
        launch()
        XCTAssertTrue(element("cloud.download.reveal").waitForExistence(timeout: 15))
        click("cloud.download.clear")
        XCTAssertTrue(element("cloud.download.reveal").waitForNonExistence(timeout: 12))
        XCTAssertEqual(try Data(contentsOf: output), bytes)
        click("cloud.close")
    }
}
