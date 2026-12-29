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
        app.verifyWelcomeAction(name)
    }

    private func capture(_ name: String) {
        let shot = app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : app.screenshot()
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
        app.menuBars.menuBarItems["学习"].click()
        XCTAssertTrue(app.menuBars.menuItems["查找资料"].isEnabled)
        for name in ["新建课程…", "移入回收站", "放大文字"] {
            XCTAssertTrue(app.menuBars.menuItems[name].exists)
            XCTAssertFalse(app.menuBars.menuItems[name].isEnabled)
        }
        app.typeKey(.escape, modifierFlags: [])
        capture("80-world-tree")
        let width = marker.frame.width
        tap("atlas.zoomIn")
        XCTAssertGreaterThan(marker.frame.width, width)
        capture("81-tree-zoom")
        tap("atlas.fit")
        tap("atlas.node." + roots)
        app.menuBars.menuBarItems["资料视图"].click()
        XCTAssertTrue(app.menuBars.menuItems["折叠所选分支"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["反转时间顺序"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        tap("atlas.fold")
        XCTAssertTrue(element("atlas.node." + pdf).waitForNonExistence(timeout: 5))
        capture("82-tree-folded")
        app.menuBars.menuBarItems["资料视图"].click()
        XCTAssertTrue(app.menuBars.menuItems["展开所选分支"].isEnabled)
        captureOpenMenu(app, "资料视图", "82-menu-folded")
        app.typeKey(.escape, modifierFlags: [])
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

    func testDiscreteZoomSettlesAroundTheSameFileInBothModes() {
        launch()
        tap("library.tree")
        for mode in ["tree", "timeline"] {
            if mode == "timeline" { app.typeKey("4", modifierFlags: .command) }
            let id = "atlas.node." + word
            tap(id)
            let marker = element(id)
            let start = marker.frame
            for (i, stops) in [0.35, 0.70, 0.35, 0.0].enumerated() {
                let increasing = i < 2
                tap(increasing ? "atlas.zoomIn" : "atlas.zoomOut")
                let expected = start.width * exp2(stops)
                let ready = NSPredicate { obj, _ in
                    guard let target = obj as? XCUIElement, target.exists else { return false }
                    return abs(target.frame.width - expected) < 3
                }
                let settled = XCTNSPredicateExpectation(predicate: ready, object: marker)
                XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
                XCTAssertEqual(marker.frame.midX, start.midX, accuracy: 2)
                XCTAssertEqual(marker.frame.midY, start.midY, accuracy: 2)
            }
            XCTAssertEqual(marker.frame.width, start.width, accuracy: 2)
        }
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
        let search = app.windows.firstMatch.searchFields.matching(
            NSPredicate(format: "placeholderValue == %@", "查找资料")
        ).firstMatch
        search.click()
        app.typeStudyLiteral("tram", in: search)
        app.submitSearchIfComposing(search, result: element("atlas.nextMatch"))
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

    private func openLibrary(_ url: URL) {
        app.launch()
        tap("welcome.open")
        chooseFolder(url)
        XCTAssertTrue(element("library.timeline").waitForExistence(timeout: 12))
    }

    private func chooseFolder(_ url: URL) {
        app.chooseReviewPlanFolder(url)
    }

    func testDenseFilesSpineDragAndSlider() throws {
        let fm = FileManager.default
        let root = app.testPanelFolder()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let titles = [
            "导论", "读书摘录", "时间与空间", "单元测验", "实验记录", "词根", "构词法",
            "听力练习", "配方法", "几何证明", "旅行札记", "图表练习", "写作任务", "声调标记",
            "课堂记录", "每周小结", "模拟试卷", "订正记录", "小组讨论", "阅读理解",
        ]
        for (i, name) in titles.enumerated() {
            let url = root.appendingPathComponent(name + ".txt")
            try "学习资料 \(i)".write(to: url, atomically: true, encoding: .utf8)
            // Twelve files share the exact same instant. Four days on each
            // side anchor the complete time domain without altering any IDs.
            let day = i < 4 ? i - 4 : (i >= 16 ? i - 15 : 0)
            let time = Date(timeIntervalSince1970: 1778072400 + Double(day * 86400))
            try fm.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
        }
        openLibrary(root)
        tap("library.timeline")
        let surface = element("atlas.surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 8))
        let file = element("atlas.node.loose:实验记录.txt")
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        let count = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "atlas.node.loose:")).count
        XCTAssertEqual(count, titles.count)
        capture("90-dense-branches")
        let spine = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        spine.click(forDuration: 0.15, thenDragTo: spine.withOffset(CGVector(dx: 0, dy: 135)))
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        capture("91-spine-drag")
        tap("atlas.compact")
        tap("atlas.node.loose:实验记录.txt")
        XCTAssertTrue(element("atlas.adopt").isEnabled)
        XCTAssertFalse(element("atlas.date").exists)
        let slider = element("atlas.length")
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.014, dy: 0.5))
        thumb.click(
            forDuration: 0.25, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.5)))
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        XCTAssertTrue(file.waitForExistence(timeout: 4))
        capture("92-time-scrub")
        tap("atlas.compact")
        XCTAssertFalse(element("atlas.shorten").isEnabled)
        XCTAssertTrue(element("atlas.node.loose:导论.txt").waitForExistence(timeout: 4))
        let branch = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.55))
        let position = file.frame.midX
        branch.click(forDuration: 0.15, thenDragTo: branch.withOffset(CGVector(dx: 50, dy: 0)))
        XCTAssertEqual(file.frame.midX - position, 50, accuracy: 3)
        tap("atlas.fit")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element("atlas.zoomIn").waitForExistence(timeout: 5))
        XCTAssertTrue(element("atlas.node.loose:实验记录.txt").waitForExistence(timeout: 5))
        let leaves = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "atlas.node.loose:"))
        XCTAssertEqual(leaves.count, titles.count)
        XCTAssertGreaterThan(Set(leaves.allElementsBoundByIndex.map { Int($0.frame.midY.rounded()) }).count, 2)
        capture("93-flat-tree")
    }

    func testPreserveSelectionAcrossWindowsAndFoldedBranches() {
        launch()
        tap("library.tree")
        tap("atlas.node." + roots)
        tap("atlas.fold")
        XCTAssertTrue(element("atlas.node." + pdf).waitForNonExistence(timeout: 5))
        app.typeKey("4", modifierFlags: .command)
        tap("atlas.node." + pdf)
        tap("atlas.lengthen")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element("atlas.node." + pdf).waitForExistence(timeout: 6))
        XCTAssertEqual(element("atlas.selection").value as? String, "讲义.pdf")
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        app.typeKey("n", modifierFlags: .command)
        let second = app.windows.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.9)
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element("atlas.node." + roots).waitForExistence(timeout: 6))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "atlas.reverse").count, 1)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(second.waitForNonExistence(timeout: 6))
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        tap("atlas.back")
        XCTAssertTrue(element("library.timeline").waitForExistence(timeout: 6))
    }

    func testTimeSheetRejectsExternalChange() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Starter")
        let root = app.testPanelFolder()
        try FileManager.default.copyItem(at: source, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        openLibrary(root)
        tap("library.timeline")
        tap("atlas.node." + word)
        tap("atlas.date")
        let file = root.appendingPathComponent("雅思/日常生活/日常作息/词汇.md")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let changed = raw.replacingOccurrences(of: "2026-05-04T13:06:00Z", with: "2026-05-05T08:15:00Z")
        XCTAssertNotEqual(raw, changed)
        try changed.write(to: file, atomically: true, encoding: .utf8)
        // Let the automatic foreground reader accept the second writer's
        // snapshot while the original form is still on screen.
        Thread.sleep(forTimeInterval: 2.5)
        tap("atlas.dateSave")
        let alert = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "所选资料或日期已变化")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), changed)
        capture("94-date-conflict")
    }

    @MainActor func testMapAccessibilityAndCompactWindow() throws {
        launch()
        tap("library.tree")
        XCTAssertTrue(element("atlas.node." + word).waitForExistence(timeout: 8))
        func checkAccessibility() throws {
            continueAfterFailure = true
            defer { continueAfterFailure = false }
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .contrast, .hitRegion]) {
                issue in
                print(
                    "AX atlas", issue.compactDescription, issue.detailedDescription,
                    issue.element?.identifier ?? "",
                    String(describing: issue.element?.frame), String(describing: issue.element?.elementType))
                return false
            }
        }
        try checkAccessibility()
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(element("atlas.reverse").waitForExistence(timeout: 5))
        try checkAccessibility()
        let window = app.windows.firstMatch
        let initial = window.frame
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(
            CGVector(dx: -5, dy: -5))
        corner.click(forDuration: 0.2, thenDragTo: corner.withOffset(CGVector(dx: -510, dy: -320)))
        Thread.sleep(forTimeInterval: 0.65)
        XCTAssertLessThan(window.frame.width, initial.width)
        tap("atlas.fit")
        capture("95-compact-timeline")
        app.typeKey("3", modifierFlags: .command)
        tap("atlas.fit")
        capture("96-compact-tree")
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(
            CGVector(dx: -5, dy: -5))
        edge.click(
            forDuration: 0.2,
            thenDragTo: edge.withOffset(
                CGVector(
                    dx: initial.width - window.frame.width, dy: initial.height - window.frame.height)))
    }

    func testExtremeSliderKeepsSelectedFileAndResumes() {
        launch()
        tap("library.timeline")
        tap("atlas.node." + word)
        let slider = element("atlas.length")
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.014, dy: 0.5))
        thumb.click(
            forDuration: 0.25, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.999, dy: 0.5)))
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        XCTAssertTrue(element("atlas.node." + word).waitForExistence(timeout: 5))
        let chosen = element("atlas.node." + word)
        let original = chosen.frame
        capture("97-high-time-zoom")
        app.typeKey("r", modifierFlags: [.command, .option])
        XCTAssertTrue(chosen.waitForExistence(timeout: 4))
        app.terminate()
        app.launch()
        XCTAssertTrue(chosen.waitForExistence(timeout: 10))
        XCTAssertEqual(chosen.frame.midY, original.midY, accuracy: 3)
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        tap("atlas.compact")
        XCTAssertTrue(element("atlas.node." + pdf).waitForExistence(timeout: 4))
        XCTAssertFalse(element("atlas.shorten").isEnabled)
    }

    func testDrillDownAndReturnWithoutChangingFiles() {
        launch()
        tap("library.tree")
        tap("atlas.node." + roots)
        tap("atlas.open")
        XCTAssertTrue(element("atlas.root").waitForExistence(timeout: 6))
        XCTAssertTrue(element("atlas.node." + word).waitForNonExistence(timeout: 5))
        tap("atlas.node." + pdf)
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(element("atlas.node." + pdf).waitForExistence(timeout: 5))
        XCTAssertFalse(element("atlas.node." + word).exists)
        tap("atlas.root")
        if !element("atlas.root").waitForNonExistence(timeout: 2), element("atlas.root").isEnabled {
            app.activate()
            element("atlas.root").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        XCTAssertTrue(element("atlas.node." + word).waitForExistence(timeout: 5))
        tap("atlas.browse")
        tap("atlas.jump." + word)
        XCTAssertEqual(element("atlas.selection").value as? String, "词汇")
        app.typeKey("3", modifierFlags: .command)
        tap("atlas.reveal")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55").waitForExistence(timeout: 6))
    }

    func testLargeNestedLibrarySearchAndNavigation() throws {
        executionTimeAllowance = 240
        let fm = FileManager.default
        let root = app.testPanelFolder()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for i in 0..<1600 {
            let bundle = root.appendingPathComponent("小组-\(i/40)")
            if i.isMultiple(of: 40) { try fm.createDirectory(at: bundle, withIntermediateDirectories: true) }
            let url = bundle.appendingPathComponent("Lesson\(i).txt")
            try Data("测试记录 \(i)".utf8).write(to: url)
            try fm.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1600000000 + Double(i) * 3600)],
                ofItemAtPath: url.path)
        }
        openLibrary(root)
        tap("library.tree")
        let summary = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "atlas.node.summary:"))
            .firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        capture("98-large-library")
        summary.click()
        XCTAssertTrue(element("atlas.selection").waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command)
        let search = app.windows.firstMatch.searchFields.matching(
            NSPredicate(format: "placeholderValue == %@", "查找资料")
        ).firstMatch
        search.click()
        // The numeric suffix uniquely identifies this physical file in
        // the 1,600-file fixture, irrespective of the active input source.
        search.typeText("1234")
        let next = element("atlas.nextMatch")
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.click()
        let id = "atlas.node.loose:小组-30/Lesson1234.txt"
        XCTAssertTrue(element(id).waitForExistence(timeout: 6))
        app.typeKey("4", modifierFlags: .command)
        tap("atlas.reveal")
        let file = element(id)
        XCTAssertTrue(file.waitForExistence(timeout: 6))
        let before = file.frame
        let slider = element("atlas.length")
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.014, dy: 0.5))
        thumb.click(
            forDuration: 0.3, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)))
        XCTAssertTrue(element("atlas.shorten").isEnabled)
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        XCTAssertEqual(file.frame.midY, before.midY, accuracy: 2)
        XCTAssertEqual(file.frame.midX, before.midX, accuracy: 2)
        tap("atlas.reverse")
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        capture("99-large-focus")
        tap("atlas.fit")
        XCTAssertTrue(summary.waitForExistence(timeout: 6))
    }

    func testLooseFileCanBeAdoptedAndDatedWithoutChangingOriginal() throws {
        let fm = FileManager.default
        let root = app.testPanelFolder()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("课堂手稿.txt")
        let content = Data("classroom notebook".utf8)
        let date = Date(timeIntervalSince1970: 1626852000)
        openLibrary(root)
        tap("library.timeline")
        XCTAssertTrue(element("atlas.emptyImport").waitForExistence(timeout: 5))
        XCTAssertFalse(element("atlas.length").exists)
        XCTAssertFalse(element("atlas.surface").exists)
        capture("76-empty-timeline")
        try content.write(to: original, options: .atomic)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: original.path)
        tap("atlas.node.loose:课堂手稿.txt")
        tap("atlas.adopt")
        tap("update.apply")
        XCTAssertTrue(element("atlas.date").waitForExistence(timeout: 12))
        XCTAssertEqual(element("atlas.selection").value as? String, "课堂手稿")
        tap("atlas.date")
        XCTAssertFalse(element("atlas.dateReset").exists)
        tap("atlas.dateSave")
        XCTAssertTrue(element("atlas.dateSave").waitForNonExistence(timeout: 6))
        tap("atlas.date")
        XCTAssertTrue(element("atlas.dateReset").waitForExistence(timeout: 5))
        capture("75-personal-time")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("atlas.dateSave").waitForNonExistence(timeout: 6))
        app.typeKey("z", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.6)
        tap("atlas.date")
        XCTAssertTrue(element("atlas.dateSave").waitForExistence(timeout: 6))
        XCTAssertFalse(element("atlas.dateReset").exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("atlas.dateSave").waitForNonExistence(timeout: 6))
        app.typeKey("z", modifierFlags: [.shift, .command])
        Thread.sleep(forTimeInterval: 0.6)
        tap("atlas.date")
        XCTAssertTrue(element("atlas.dateReset").waitForExistence(timeout: 6))
        tap("atlas.dateReset")
        XCTAssertTrue(element("atlas.dateReset").waitForNonExistence(timeout: 6))
        XCTAssertEqual(try Data(contentsOf: original), content)
        XCTAssertEqual(try fm.attributesOfItem(atPath: original.path)[.modificationDate] as? Date, date)
    }

    func testIndependentTimeRevisionWhileBrowsing() throws {
        executionTimeAllowance = 150
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Chronology")
        let leaf = "atlas.node.module:A60DDD53-D0BE-483F-B83D-ADC544AF5533"
        let grass = "atlas.node.module:61392688-B102-41EE-8A3A-F3527D57915E"
        let rock = "atlas.node.module:ADFD2365-6FD5-43BE-A2E8-23F8390D6318"
        let lesson = "atlas.node.lesson:EF3DF896-6409-496E-BEB9-EECBD50647AA"
        app.launch()
        tap("welcome.import")
        chooseFolder(root.appendingPathComponent("v1"))
        tap("update.apply")
        tap("library.timeline")
        let selected = element(rock)
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        let initial = try XCTUnwrap(selected.value as? String)
        let same = try XCTUnwrap(element(leaf).value as? String)
        XCTAssertEqual(element(grass).value as? String, same)
        XCTAssertNotEqual(initial, same)
        tap(rock)
        app.typeKey("i", modifierFlags: [.shift, .command])
        chooseFolder(root.appendingPathComponent("v2"))
        tap("update.apply")
        let updated = NSPredicate(format: "identifier == %@ AND value != %@", rock, initial)
        XCTAssertTrue(app.buttons.matching(updated).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(element("atlas.selection").value as? String, "黄叶停留")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element(lesson).waitForExistence(timeout: 8))
        XCTAssertEqual(element(lesson).label, "青石溪晨间观测")
        capture("77-observation-tree")
        app.typeKey("4", modifierFlags: .command)
        tap("atlas.fit")
        tap(rock)
        let slider = element("atlas.length")
        let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.014, dy: 0.5))
        thumb.click(
            forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
        XCTAssertTrue(element(leaf).waitForExistence(timeout: 6))
        XCTAssertEqual(element(leaf).frame.midY, element(grass).frame.midY, accuracy: 2)
        XCTAssertGreaterThan(selected.frame.midY, element(leaf).frame.midY + 60)
        capture("78-observation-timeline")
        app.terminate()
        app.launch()
        XCTAssertTrue(element(rock).waitForExistence(timeout: 10))
        tap("atlas.open")
        XCTAssertTrue(element("edit.95FE09BE-8D1D-4A58-98BD-8C7E1AB8EE04").waitForExistence(timeout: 8))
    }

    func testMultipleTimeWarningsClearAfterRepair() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Starter")
        let root = app.testPanelFolder()
        try FileManager.default.copyItem(at: source, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        var originals = [URL: String]()
        for path in ["雅思/日常生活/日常作息/词汇.md", "数学/复数/复数根/例题.md"] {
            let file = root.appendingPathComponent(path)
            let raw = try String(contentsOf: file, encoding: .utf8)
            let faulty = raw.replacingOccurrences(of: "Z\"}", with: "\"}")
            XCTAssertNotEqual(raw, faulty)
            originals[file] = raw
            try faulty.write(to: file, atomically: true, encoding: .utf8)
        }
        openLibrary(root)
        tap("library.timeline")
        tap("library.warnings")
        XCTAssertTrue(element("library.warning.0").waitForExistence(timeout: 6))
        XCTAssertTrue(element("library.warning.1").waitForExistence(timeout: 6))
        capture("79-time-warnings")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("library.warning.1").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("atlas.reverse").exists)
        for (url, raw) in originals { try raw.write(to: url, atomically: true, encoding: .utf8) }
        XCTAssertTrue(element("library.warnings").waitForNonExistence(timeout: 12))
        XCTAssertTrue(element("atlas.node." + word).waitForExistence(timeout: 5))
    }
}
