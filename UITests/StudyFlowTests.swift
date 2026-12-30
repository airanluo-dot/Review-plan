import AppKit
import XCTest

final class StudyFlowTests: XCTestCase {
    private var app: XCUIApplication!
    private let profile = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["REVIEW_PLAN_TEST_PROFILE"] = profile
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launch()
    }

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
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
        app.verifyWelcomeAction(name)
    }

    // Exercise first use in the real StudyWorkspace window rather than
    // treating a hosting view's transparent backing bitmap as a UI result.
    func testAcademicFirstCourseFromSelectedLesson() {
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        XCTAssertTrue(element("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55").waitForExistence(timeout: 8))
        app.typeKey("7", modifierFlags: .command)
        let setup = element("academics.setup")
        XCTAssertTrue(setup.waitForExistence(timeout: 8), "First-course button must retain its own accessibility identifier")
        XCTAssertEqual(setup.label, "建立第一门课程…")
        XCTAssertTrue(setup.isEnabled && setup.isHittable, "First-course button must be actionable in the real window")
        XCTAssertGreaterThan(setup.frame.width, 0)
        XCTAssertGreaterThan(setup.frame.height, 0)
        capture("95-academic-first-use")
        setup.click()
        for identifier in ["academics.setup.school", "academics.setup.term", "academics.setup.course"] {
            let item = element(identifier)
            XCTAssertTrue(item.waitForExistence(timeout: 8), identifier)
            // Form content may scroll in a compact window; the school
            // field is visible at the start and the other inputs must exist.
            XCTAssertTrue(item.isEnabled, identifier)
        }
        XCTAssertTrue(element("academics.setup.school").isHittable)
        let save = element("academics.save")
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isHittable)
        capture("96-academic-first-course-form")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("academics.setup.school").waitForNonExistence(timeout: 8))
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        XCTAssertTrue(setup.isHittable)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(element("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55").waitForExistence(timeout: 8))
        print("ACADEMIC_FIRST_USE source=actual-application setupHittable=true formOpened=true readingRestored=true")
    }

    func testLearningWorkspacesAndNativeClassroomRoundTrip() {
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        let word = "E9AFCA2F-5869-4944-9637-5B13F9A9CC55"
        for (key, expected, shot) in [
            ("5", "math.notebook", "90-mathematics"),
            ("6", "english.search", "91-english"),
            ("7", "academics.setup", "92-academics"),
            ("8", "classroom.new", "93-classroom"),
        ] {
            app.typeKey(key, modifierFlags: .command)
            XCTAssertTrue(element(expected).waitForExistence(timeout: 8), expected)
            capture(shot)
        }
        tap("classroom.new")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.click()
        app.typeStudyLiteral("Study 8246", in: editor)
        tap("classroom.save")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(element("classroom.actions").waitForExistence(timeout: 8))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(element("edit." + word).waitForExistence(timeout: 8))
        app.typeKey("o", modifierFlags: [.command, .shift])
        let query = element("quickFind.query")
        XCTAssertTrue(query.waitForExistence(timeout: 6))
        query.click()
        query.typeText("8246")
        let result = app.staticTexts.matching(NSPredicate(format: "value CONTAINS '8246'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        query.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("classroom.actions").waitForExistence(timeout: 8))
        capture("94-private-search-result")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("library.review").waitForExistence(timeout: 10))
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(element("classroom.actions").waitForExistence(timeout: 8))
    }

    func testStudyAndResume() {
        XCTAssertTrue(element("welcome.example").waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["学习"].click()
        for title in ["专注阅读", "新建课程…", "重命名课次…", "移入回收站", "切换到画布", "收藏"] {
            let item = app.menuBars.menuItems[title]
            XCTAssertTrue(item.exists, title)
            XCTAssertFalse(item.isEnabled, title)
        }
        captureOpenMenu(app, "学习", "01-menu-no-selection")
        app.typeKey(.escape, modifierFlags: [])
        capture("01-welcome")
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        capture("02-vocabulary")
        app.typeKey("d", modifierFlags: .command)
        app.menuBars.menuBarItems["学习"].click()
        XCTAssertTrue(app.menuBars.menuItems["取消收藏"].waitForExistence(timeout: 4))
        captureOpenMenu(app, "学习", "02-menu-favorite")
        app.menuBars.menuItems["取消收藏"].click()
        app.typeKey("k", modifierFlags: .command)
        tap("note")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.click()
        app.typeStudyLiteral("Recall twice", in: editor)
        capture("03-note")
        tap("editor.done")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 10))
        capture("04-reopen")
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.click()
        app.typeStudyLiteral("tram", in: search)
        app.submitSearchIfComposing(
            search, result: app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'tram'")).firstMatch)
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'tram'")).firstMatch.waitForExistence(
                timeout: 5))
        search.typeKey(.return, modifierFlags: [])
        capture("05-search")
        app.typeKey("b", modifierFlags: [.command, .option])
        XCTAssertTrue(element("canvas.surface").waitForExistence(timeout: 6))
        capture("06-board")
        tap("canvas.palette")
        tap("canvas.fit")
        let intro = "8C6CC72E-61AE-4E79-89F1-8F839A9841D8"
        let original = element("canvas.object." + intro)
        let source = element("canvas.source." + intro)
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        let frame = original.frame
        source.click(forDuration: 0.7, thenDragTo: element("canvas.surface"))
        XCTAssertNotEqual(original.frame.origin, frame.origin)
        capture("07-drop")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(original.frame.minX, frame.minX, accuracy: 2)
        XCTAssertEqual(original.frame.minY, frame.minY, accuracy: 2)
    }

    func testVocabularyRecallHistoryAndReturnToOriginalBlock() {
        let commute = "E9AFCA2F-5869-4944-9637-5B13F9A9CC55"
        let rushHour = "6ACB04DD-5472-4BB6-B824-0D4B0323CEE7"
        tap("welcome.example")
        tap("library.review")
        tap("reviewCenter.page.英语词汇")
        for (id, feedback) in [(commute, "hard"), (commute, "good"), (rushHour, "easy")] {
            tap("reviewCenter.practice." + id)
            XCTAssertTrue(element("reviewCenter.reveal").waitForExistence(timeout: 5))
            XCTAssertFalse(element("review.result." + feedback).exists)
            tap("reviewCenter.reveal")
            tap("review.result." + feedback)
        }
        let count = element("reviewCenter.count")
        let finished = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS '2 个不同词条' AND value CONTAINS '3 次'"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 10), .completed)
        capture("08-review-vocabulary")
        tap("reviewCenter.page.完整历史")
        tap("reviewCenter.jump." + rushHour)
        XCTAssertTrue(element("review." + rushHour).waitForExistence(timeout: 10))
        app.typeKey("k", modifierFlags: .command)
        tap("review." + commute)
        tap("review.history")
        XCTAssertTrue(element("reviewCenter.filteredHistory").waitForExistence(timeout: 6))
        XCTAssertTrue(element("reviewCenter.jump." + commute).waitForExistence(timeout: 6))
        XCTAssertFalse(element("reviewCenter.jump." + rushHour).exists)
        tap("reviewCenter.done")
    }

    func testIndependentCourseUpdate() {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Editorial")
        func importVersion(_ name: String) {
            app.chooseReviewPlanFolder(folder.appendingPathComponent(name))
            tap("update.apply")
        }
        tap("welcome.import")
        XCTAssertTrue(
            app.dialogs.firstMatch.waitForExistence(timeout: 4) || app.sheets.firstMatch.exists
                || app.windows.count > 1)
        importVersion("v1")
        tap("天文英语")
        tap("流星")
        app.typeKey("k", modifierFlags: .command)
        tap("note")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        app.typeStudyLiteral("Look up tonight", in: editor)
        tap("editor.done")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 6))
        capture("11-independent-first")
        app.typeKey("i", modifierFlags: [.command, .shift])
        Thread.sleep(forTimeInterval: 1)
        importVersion("v2")
        XCTAssertTrue(element("流星与星座").waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 10))
        XCTAssertTrue(element("流星与星座").exists)
        capture("12-independent-resume")
    }

    func testMathAndHandout() {
        app.terminate()
        app.launchEnvironment["REVIEW_PLAN_DARK"] = "1"
        app.launch()
        tap("welcome.example")
        tap("数学")
        tap("复数根")
        tap("例题")
        capture("21-math")
        tap("attachments")
        tap("讲义.pdf")
        tap("pdf-next")
        capture("22-pdf")
        tap("attachment-close")
        tap("toggle.focus")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(element("数学").exists)
        capture("23-reading")
        app.menuBars.menuBarItems["学习"].click()
        app.menuBars.menuItems["恢复分栏"].click()
        app.typeKey("b", modifierFlags: [.option, .command])
        tap("canvas.note")
        let field = element("canvas.editor")
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        app.typeStudyLiteral("z = -1 + 2i", in: field)
        tap("canvas.done")
        tap("canvas.fit")
        let fittedZoom = element("canvas.zoomValue")
        XCTAssertTrue(fittedZoom.waitForExistence(timeout: 4))
        let zoomLabel = fittedZoom.value as? String
        XCTAssertFalse(zoomLabel?.isEmpty ?? true)
        capture("24-canvas")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("canvas.surface").waitForExistence(timeout: 10))
        XCTAssertTrue(fittedZoom.waitForExistence(timeout: 4))
        XCTAssertEqual(fittedZoom.value as? String, zoomLabel)
        capture("25-restored-layout")
    }

    func testExternalAtomicWriteInForeground() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Editorial/v1")
        let destination = app.testPanelFolder()
        try FileManager.default.copyItem(at: source, to: destination)
        defer { try? FileManager.default.removeItem(at: destination) }
        tap("welcome.open")
        app.chooseReviewPlanFolder(destination, expectedChild: "天文英语")
        tap("天文英语")
        tap("流星")
        app.typeKey("k", modifierFlags: .command)
        let folder = destination.appendingPathComponent("天文英语/夜空观测/流星")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(files.first(where: { $0.pathExtension == "md" }))
        let original = try String(contentsOf: file, encoding: .utf8)
        let corrected = original.replacingOccurrences(of: "观测词汇", with: "外部修订")
        try corrected.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(element("外部修订").waitForExistence(timeout: 12))
        capture("31-external")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("外部修订").waitForExistence(timeout: 10))
        capture("32-bookmark")

        let longText = (1...90).map { "Field note \($0) · 在夜空中找出对应星座，记录观测时间和方位。" }.joined(separator: "\n\n")
        let lecture = corrected.replacingOccurrences(of: "外部修订", with: "长讲义") + "\n" + longText
        try lecture.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(element("长讲义").waitForExistence(timeout: 12))
        let window = app.windows.firstMatch
        let reader = try XCTUnwrap(
            app.scrollViews.allElementsBoundByIndex.first {
                $0.frame.width > window.frame.width * 0.5 && $0.frame.height > 300
                    && $0.frame.height < window.frame.height
            })
        let body = app.textViews["学习正文"].firstMatch
        let before = body.frame.minY
        reader.scroll(byDeltaX: 0, deltaY: -840)
        Thread.sleep(forTimeInterval: 1.3)
        let scrolled = body.frame.minY
        XCTAssertLessThan(scrolled, before - 30)
        capture("33-long-position")
        app.terminate()
        app.launch()
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 0.7)
        capture("34-long-resume")
        XCTAssertEqual(body.frame.minY, scrolled, accuracy: 8)
    }

    func testEditingAutosavesWithoutLosingNewlineOrUndo() {
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        tap("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        app.typeStudyLiteral("First line", in: editor)
        app.typeKey(.return, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1.2)
        app.typeStudyLiteral("Second line", in: editor)
        XCTAssertEqual(editor.value as? String, "First line\nSecond line")
        editor.typeKey("z", modifierFlags: .command)
        XCTAssertNotEqual(editor.value as? String, "First line\nSecond line")
        editor.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(editor.value as? String, "First line\nSecond line")
        tap("editor.done")
        app.terminate()
        app.launch()
        tap("edit.E9AFCA2F-5869-4944-9637-5B13F9A9CC55")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        XCTAssertEqual(editor.value as? String, "First line\nSecond line")
        capture("41-editor")
        tap("editor.done")
    }

    func testWindowCommandScope() {
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        Thread.sleep(forTimeInterval: 0.7)
        app.typeKey("n", modifierFlags: .command)
        let second = app.windows.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.6)
        app.typeKey("b", modifierFlags: [.command, .option])
        XCTAssertTrue(element("canvas.surface").waitForExistence(timeout: 6))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "canvas.surface").count, 1)
        app.menuBars.menuBarItems["学习"].click()
        XCTAssertTrue(app.menuBars.menuItems["切换到阅读"].isEnabled)
        XCTAssertTrue(app.menuBars.menuItems["专注画布"].isEnabled)
        XCTAssertFalse(app.menuBars.menuItems["放大文字"].isEnabled)
        captureOpenMenu(app, "学习", "42-menu-board")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("canvas.surface").exists)
        app.menuBars.menuBarItems["学习"].click()
        XCTAssertTrue(app.menuBars.menuItems["切换到画布"].isEnabled)
        XCTAssertTrue(app.menuBars.menuItems["放大文字"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        tap("cards")
        capture("42-card-view")
    }

    @MainActor func testReadingAccessibilityAndWindowSizes() throws {
        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        continueAfterFailure = true
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .contrast, .hitRegion]) { issue in
            print(
                "AX review", issue.compactDescription, issue.detailedDescription, issue.element?.identifier ?? "",
                String(describing: issue.element?.frame))
            return false
        }
        continueAfterFailure = false
        let window = app.windows.firstMatch
        let initial = window.frame
        let fullScreen = window.buttons["_XCUI:FullScreenWindow"]
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 4))
        fullScreen.click()
        Thread.sleep(forTimeInterval: 1.8)
        let expanded = window.frame
        print("Window frames", initial, expanded)
        capture("51-full-screen")
        XCTAssertGreaterThan(expanded.height, initial.height)
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 1.2)
        if window.frame.height > initial.height + 1 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.001)).hover()
            Thread.sleep(forTimeInterval: 1)
            fullScreen.click()
            Thread.sleep(forTimeInterval: 1.5)
        }
        XCTAssertEqual(initial.height, window.frame.height, accuracy: 2)
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -5, dy: -5))
        let originalWidth = window.frame.width
        let originalHeight = window.frame.height
        edge.click(forDuration: 0.3, thenDragTo: edge.withOffset(CGVector(dx: -520, dy: -270)))
        Thread.sleep(forTimeInterval: 0.8)
        capture("52-narrow")
        XCTAssertLessThan(window.frame.width, originalWidth)
        XCTAssertTrue(element("词汇").exists)
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -5, dy: -5))
        let growth = CGVector(dx: originalWidth - window.frame.width, dy: originalHeight - window.frame.height)
        corner.click(forDuration: 0.3, thenDragTo: corner.withOffset(growth))
        Thread.sleep(forTimeInterval: 0.6)
    }

    private func fileMenu(_ name: String) {
        app.menuBars.menuBarItems["文件"].click()
        app.menuBars.menuItems[name].click()
    }

    func testPrivateBackupThroughFilePanels() throws {
        executionTimeAllowance = 180
        let fm = FileManager.default
        let parent = app.testPanelFolder()
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: parent) }

        func choose(_ folder: URL) {
            app.chooseReviewPlanFolder(folder)
        }

        tap("welcome.example")
        tap("雅思")
        tap("日常作息")
        tap("词汇")
        tap("note")
        let editor = element("native-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        app.typeStudyLiteral("Keep my notes private", in: editor)
        tap("editor.done")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 6))
        fileMenu("完整私人备份…")
        choose(parent)
        var archive: URL?
        for _ in 0..<40 {
            let files = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            archive = files.first { $0.pathExtension == "reviewbackup" }
            if archive != nil { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let backup = parent.appendingPathComponent("Test.reviewbackup")
        try fm.moveItem(at: XCTUnwrap(archive), to: backup)
        fileMenu("我的资料库")
        XCTAssertTrue(element("选择一个课次").waitForExistence(timeout: 6))
        fileMenu("恢复私人备份…")
        choose(backup)
        XCTAssertTrue(element("restore.confirm").waitForExistence(timeout: 8))
        capture("61-restore-review")
        tap("restore.confirm")
        XCTAssertTrue(element("private.note.text").waitForExistence(timeout: 8))
        capture("62-restored")
    }

    @MainActor func testLargeImageInboxAndTrash() throws {
        // Create a 25-megapixel scan using only the repository's fictional PDF.
        let original = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Starter/数学/复数/复数根/附件/讲义.pdf")
        let pdf = try XCTUnwrap(CGPDFDocument(original as CFURL))
        let page = try XCTUnwrap(pdf.page(at: 1))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 4200, height: 5950,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4200, height: 5950))
        context.scaleBy(x: 10, y: 10)
        context.drawPDFPage(page)
        let scan = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let bytes = try XCTUnwrap(scan.representation(using: .png, properties: [:]))
        let folder = app.testPanelFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Algebra.png")
        try bytes.write(to: file)
        tap("welcome.import")
        app.chooseReviewPlanFolder(folder)
        XCTAssertTrue(element("update.apply").waitForExistence(timeout: 10))
        capture("71-loose-import")
        tap("update.apply")
        tap("Algebra")
        tap("attachments")
        tap("Algebra.png")
        XCTAssertTrue(element("已限制预览分辨率").waitForExistence(timeout: 10))
        capture("72-image")
        app.typeKey("=", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.4)
        capture("73-zoomed-image")
        tap("attachment-close")
        app.menuBars.menuBarItems["学习"].click()
        app.menuBars.menuItems["移入回收站"].click()
        tap("移入回收站")
        XCTAssertTrue(element("Algebra").waitForNonExistence(timeout: 8))
        tap("回收站")
        XCTAssertTrue(element("恢复").waitForExistence(timeout: 5))
        capture("74-trash")
        tap("恢复")
        XCTAssertTrue(element("回收站为空").waitForExistence(timeout: 8))
        tap("待整理")
        tap("Algebra")
        XCTAssertTrue(element("attachments").exists)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testInvalidSourceLeavesLocalLibraryUsable() {
        XCTAssertTrue(element("welcome.example").waitForExistence(timeout: 6))
        fileMenu("我的资料库")
        XCTAssertTrue(element("选择一个课次").waitForExistence(timeout: 8))
        fileMenu("检查资料更新…")
        let repository = element("github.repository")
        XCTAssertTrue(repository.waitForExistence(timeout: 8))
        repository.click()
        repository.typeKey("a", modifierFlags: .command)
        app.typeStudyLiteral("missing-owner", in: repository)
        tap("github.check")
        XCTAssertTrue(element("github.message").waitForExistence(timeout: 4))
        capture("63-source-validation")
        tap("github.cancel")
        XCTAssertTrue(element("选择一个课次").waitForExistence(timeout: 4))
    }
}

extension XCTestCase {
    /// Only the open application menu is relevant. Never capture the entire desktop.
    func captureOpenMenu(_ app: XCUIApplication, _ title: String, _ name: String) {
        let menu = app.menuBars.menuBarItems[title].menus.firstMatch
        guard menu.exists, !menu.frame.isEmpty else { return }
        let evidence = XCTAttachment(screenshot: menu.screenshot())
        evidence.name = name
        evidence.lifetime = .keepAlways
        add(evidence)
    }
}

extension XCUIApplication {
    /// Short ASCII names leave room for the runner's container path, even with
    /// an input source that limits the length of uncommitted text.
    func testPanelFolder() -> URL {
        let fm = FileManager.default
        while true {
            let suffix = UUID().uuidString.prefix(8).lowercased()
            let folder = fm.temporaryDirectory.appendingPathComponent("RP-" + suffix)
            if !fm.fileExists(atPath: folder.path) { return folder }
        }
    }

    /// Use the actual macOS panel. A fixed second Return can be consumed by
    /// the input method or location sheet while the file chooser stays open.
    func chooseReviewPlanFolder(
        _ folder: URL, expectedChild: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        let picker = descendants(matching: .any).matching(identifier: "open-panel").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), file: file, line: line)
        typeKey("g", modifierFlags: [.command, .shift])
        let pathField = textFields["PathTextField"].firstMatch
        XCTAssertTrue(pathField.waitForExistence(timeout: 8), file: file, line: line)
        pathField.typeText(folder.path)
        // Long paths can reach an input method's marked-text limit. When
        // only a prefix arrived, commit it, then type the missing suffix.
        for _ in 0..<3 {
            guard let actual = pathField.value as? String, !actual.isEmpty, actual != folder.path,
                folder.path.hasPrefix(actual)
            else { break }
            pathField.typeKey(.return, modifierFlags: [])
            guard pathField.exists, let committed = pathField.value as? String,
                folder.path.hasPrefix(committed), !committed.isEmpty
            else { break }
            pathField.typeText(String(folder.path.dropFirst(committed.count)))
        }
        let complete = textFields.matching(NSPredicate(format: "value == %@", folder.path)).firstMatch
        XCTAssertTrue(complete.waitForExistence(timeout: 8), "Check the complete test path", file: file, line: line)
        typeKey(.return, modifierFlags: [])
        if !pathField.waitForNonExistence(timeout: 2) {
            // Some input sources use the first Return to confirm composing text.
            typeKey(.return, modifierFlags: [])
            XCTAssertTrue(pathField.waitForNonExistence(timeout: 10), file: file, line: line)
        }
        if let expectedChild {
            let child = picker.descendants(matching: .any).matching(identifier: expectedChild).firstMatch
            XCTAssertTrue(child.waitForExistence(timeout: 15), file: file, line: line)
        }
        let confirm = picker.buttons["OKButton"].firstMatch
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { element, _ in
                guard let button = element as? XCUIElement else { return false }
                // isHittable asks XCTest to search all possible coordinates
                // of a system sheet and can stall its AX lookup. click() still
                // must deliver the event, and the whole panel must disappear.
                return button.exists && button.isEnabled
            }, object: confirm)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, file: file, line: line)
        confirm.click()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 15), file: file, line: line)
    }
}
