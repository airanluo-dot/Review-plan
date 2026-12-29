import Foundation
import XCTest

@testable import StudyCore

final class EditingTests: XCTestCase {
    func testPauseAfterReturnDoesNotAccumulateSeparatorLines() throws {
        let first = UUID()
        let second = UUID()
        let original = try Markdown.make(header: Header(), blocks: [(first, "段落"), (second, "untouched")])
        var doc = try Markdown.parse(original, at: "课程.md")
        for index in 1...4 {
            doc = try doc.replacing(first, with: "第一行 \(index)\n")
            XCTAssertEqual(doc.source, original.replacingOccurrences(of: "段落", with: "第一行 \(index)"))
        }
        let updated = try doc.replacing(first, with: "第一行\n第二行")
        XCTAssertEqual(updated.blocks.last?.id, second)
        XCTAssertEqual(updated.blocks.last?.text, "untouched")
        XCTAssertEqual(updated.blocks.first?.text, "第一行\n第二行")
    }

    func testLongBodyKeepsUTF16BoundariesAndStillRejectsHiddenMarkers() throws {
        let first = UUID(), second = UUID()
        let body = String(repeating: "A", count: 70_000) + " 👩🏽‍💻 e\u{301}\r\n　第二行"
        let input = try Markdown.make(header: Header(title: "章节"), blocks: [(first, body), (second, "tail")])
        let doc = try Markdown.parse(input, at: "讲义.md")
        XCTAssertEqual(Array(doc.blocks[0].text.utf8), Array(body.utf8))
        let updated = try doc.replacing(second, with: "changed")
        XCTAssertTrue(updated.blocks[0].text.utf8.elementsEqual(body.utf8))
        XCTAssertEqual(updated.blocks[1].text, "changed")
        XCTAssertThrowsError(try doc.replacing(first, with: body + "\n  <!-- block {broken} -->"))
        XCTAssertThrowsError(try doc.replacing(first, with: body + "\n   ~~~"))
    }

    func testLiteralUnicodeAndTexMatching() throws {
        let id = UUID()
        let text = "全角 Ｍｏｄｅ，Café，音标 /æ/，组合 e\u{301}，$\\sqrt{16}$"
        let files = [
            "语文/review.json": try Header().encoded(),
            "语文/第一单元/review.json": try Header().encoded(),
            "语文/第一单元/混排/review.json": try Header().encoded(),
            "语文/第一单元/混排/笔记.md": Data(try Markdown.make(header: Header(), blocks: [(id, text)]).utf8),
        ]
        let index = SearchIndex(try Catalog(files: files))
        for input in ["mode", "CAFE", "音标", #"\sqrt{"#, "组合 é"] {
            XCTAssertEqual(index.search(input).first?.id, id)
        }
        XCTAssertTrue(index.search("\u{0}").isEmpty)
    }
}

extension EditingTests {
    func testSnippetStaysWithinTheMatchingLine() {
        let text = "**commute** /kəˈmjuːt/ · 动词，通勤\n\nI commute by tram.\n\nHomework"
        XCTAssertEqual(SearchIndex.snippet(text, matching: "tram"), "I commute by tram.")
        let long = String(repeating: "前文", count: 80) + "minute" + String(repeating: "词", count: 130)
        let excerpt = SearchIndex.snippet(long, matching: "MINUTE")
        XCTAssertTrue(excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
        XCTAssertTrue(excerpt.contains("minute"))
    }
}

extension EditingTests {
    func testCodeSamplesDoNotRequestAttachments() throws {
        let source = """
            ~~~md
            [只是演示](不是真的.pdf)
            ~~~
            行内 \u{60}[例](demo.txt)\u{60}，外部 [参考](https://example.org) 和 [原件](附件/词汇.pdf)。
            ![图](附件/图片.png)
            """
        let urls = try Markdown.attachments(in: source, at: "课/单元/课次/课件.md")
        XCTAssertEqual(urls, ["课/单元/课次/附件/词汇.pdf", "课/单元/课次/附件/图片.png"])
    }
}
