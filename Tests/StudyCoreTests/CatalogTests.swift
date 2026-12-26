import XCTest

@testable import StudyCore

final class CatalogTests: XCTestCase {
    private func sample(_ name: String = "Examples/Starter") throws -> [String: Data] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(name)
        var result = [String: Data]()
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        for case let path as String in enumerator {
            let url = root.appendingPathComponent(path)
            if !ContentPath.ignored(url.lastPathComponent),
                try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            {
                result[path] = try Data(contentsOf: url)
            }
        }
        return result
    }

    func testFixturesAndIncrementalSearch() throws {
        let initial = try Catalog(files: sample())
        let index = SearchIndex(initial)
        XCTAssertEqual(initial.lessons.count, 3)
        XCTAssertEqual(index.search("通勤").first?.blockID, index.search("TRAM").first?.blockID)
        XCTAssertNotNil(index.search(#"\pm\sqrt"#).first?.blockID)
        XCTAssertEqual(index.search("不存在"), [])
        let next = try Catalog(files: sample("Examples/v2"), previous: initial)
        let updated = SearchIndex(next, previous: index)
        XCTAssertLessThan(updated.updatedCount, 6)
        XCTAssertEqual(index.search("通勤").first?.blockID, updated.search("通勤").first?.blockID)
        XCTAssertEqual(index.search("复数根").first?.lessonID, updated.search("复数根").first?.lessonID)
        XCTAssertEqual(try Catalog(files: sample(), previous: initial).parsedCount, 0)
    }

    func testDocumentJumpTargetsMatchFirstContentHit() throws {
        let index = SearchIndex(try Catalog(files: sample()))
        for term in ["通勤", "  ＴＲＡＭ  ", "i", #"\pm\sqrt"#, "不存在", "", "ab\u{0}cd"] {
            let targets = index.firstMatchingBlocks(term)
            var expected = [UUID: UUID]()
            for hit in index.search(term, limit: Int.max) {
                if let module = hit.moduleID, let block = hit.blockID, expected[module] == nil {
                    expected[module] = block
                }
            }
            XCTAssertEqual(targets, expected)
        }
        XCTAssertEqual(index.firstMatchingBlocks("ＴＲＡＭ").count, 1)
        XCTAssertGreaterThan(index.firstMatchingBlocks("i").count, 1)
    }

    func testLosslessEditingAndUnknownModules() throws {
        let header =
            #"<!-- module {"id":"68e55abe-566b-46ea-b191-151240d27add","version":1,"extra":{"x":true}} -->"#
        let marker = #"<!-- block {"id":"0a9c9bb3-7634-4eb0-9871-475cba30f305","field":"保留"} -->"#
        let source = [header, marker, "原文 🌿", "", ""].joined(separator: "\r\n")
        let doc = try Markdown.parse(source, at: "a.md")
        let block = try XCTUnwrap(doc.blocks.first)
        XCTAssertEqual(block.text, "原文 🌿")
        XCTAssertEqual(
            try doc.replacing(block.id, with: "修订").source, source.replacingOccurrences(of: block.text, with: "修订"))
        XCTAssertThrowsError(try doc.replacing(block.id, with: "x\n" + marker + "\ny"))
        let unknown = try Markdown.parse(
            source.replacingOccurrences(of: #""extra""#, with: #""kind":"future","extra""#), at: "a.md")
        XCTAssertThrowsError(try unknown.replacing(block.id, with: "x"))
    }

    func testInvalidPackages() throws {
        let files = try sample()
        var duplicate = files
        let md = try XCTUnwrap(files.keys.first { $0.hasSuffix(".md") && !$0.contains("/附件/") })
        duplicate[md + ".md"] = files[md]
        XCTAssertThrowsError(try Catalog(files: duplicate))
        XCTAssertThrowsError(try Catalog(files: files.filter { !$0.key.hasSuffix(".pdf") }))
        for path in ["/tmp/abc", "../a", "x/%2e%2e", "a/./x", "a//b", "x:y", "a\\b", "a/.git/config", "a/\u{0}"] {
            XCTAssertThrowsError(try ContentPath.validate(path))
        }
        for target in ["file:///etc/passwd", "附件/../doc.pdf", "附件/%2Ftmp", "附件/%252e%252e/etc"] {
            XCTAssertThrowsError(try ContentPath.relativeAttachment(target, module: md))
        }
    }
}

extension CatalogTests {
    func testDamagedContainersAndOversizedPaths() throws {
        XCTAssertThrowsError(try Catalog.validateAttachment(Data("%PDF-broken\n%%EOF".utf8), at: "handout.pdf"))
        XCTAssertThrowsError(try Catalog.validateAttachment(Data("GIF".utf8), at: "board.gif"))
        XCTAssertThrowsError(try Catalog.validateAttachment(Data("fake".utf8), at: "board.tiff"))
        XCTAssertThrowsError(try Catalog.validateAttachment(Data("RIFFbad".utf8), at: "speech.wav"))
        XCTAssertThrowsError(try ContentPath.validate(String(repeating: "练习", count: 80)))
        #if os(macOS)
        XCTAssertThrowsError(try Catalog.validateAttachment(Data([0xff, 0xd8, 0xff, 0xd9]), at: "board.jpg"))
        #endif
    }
}

extension CatalogTests {
    func testMalformedUTF8FailsWithoutReinterpretingTheSource() throws {
        var files = try sample()
        let doc = try XCTUnwrap(files.keys.first { $0.hasSuffix(".md") })
        files[doc] = Data([0xFF, 0x00, 0xC0])
        XCTAssertThrowsError(try Catalog(files: files))
        XCTAssertEqual(files[doc], Data([0xFF, 0x00, 0xC0]))
    }
}
