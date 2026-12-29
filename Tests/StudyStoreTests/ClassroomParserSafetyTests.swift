import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class ClassroomParserSafetyTests: XCTestCase {
    private func parse(_ value: String, _ type: String) throws -> [StudyPassage] {
        try StudyDocumentParser.parse(Data(value.utf8), type: type).passages
    }

    func testTranscriptRejectsCoercedTimesAndPreservesOptionalAndConsistentValues() throws {
        for bad in [
            #"{"text":"a","start":true}"#,
            #"{"text":"a","end":false,"start":0}"#,
            #"{"text":"a","start_ms":{"value":900}}"#,
            #"{"text":"a","start":[1]}"#,
            #"{"text":"a","speaker":false}"#,
            #"{"text":"a","start":1,"start_ms":4000}"#,
            #"{"text":"a","Start":null,"start":1}"#,
            #"{"text":"a","start_ms":"0x10"}"#,
        ] {
            XCTAssertThrowsError(try parse("[" + bad + "]", "json"), bad)
        }
        let valid = """
            {"segments":[
                {"text":"intro","start":null,"end":null},
                {"text":"first","speaker":1,"start":"00:01.25","start_ms":1250,"end":4},
                {"text":"second","start_ms":1500,"end_ms":4000}
            ]}
            """
        let rows = try parse(valid, "json")
        XCTAssertEqual(rows.map(\.start), [nil, 1.25, 1.5])
        XCTAssertEqual(rows.map(\.end), [nil, 4, 4])
        XCTAssertEqual(rows[1].speaker, "1")
        XCTAssertThrowsError(try parse("start,start_ms,text\n00:03,4000,example", "csv"))
    }

    func testTimingCannotRunBackwardsOrAbsorbAnotherSubtitle() throws {
        for (type, input) in [
            ("json", #"[{"text":"a","start":8},{"text":"b"},{"text":"c","start":5}]"#),
            ("csv", "start,text\n00:15,a\n00:05,b"),
            ("tsv", "start_ms\ttext\n8000\ta\n2000\tb"),
            ("txt", "[00:02] Speaker 1: A\n[00:01] Speaker 2: B"),
            ("txt", "[00:01] Teacher: A\n[00:72] Speaker 2: B"),
            ("txt", "[00:01] Teacher: A\n[00:02]\n[00:03] B"),
            ("txt", "[00:01] Teacher: A\n[00:02] Student:"),
            ("srt", "1\n00:00 --> 00:02\nA\n2\n00:02 --> 00:04\nB"),
            ("vtt", "WEBVTT\n00:00.5 --> 00:03.0\nA"),
            ("vtt", "WEBVTT\n\n00:00.5 --> 00:03.0\nA\n00:06.0 --> 00:07.0\nB"),
        ] {
            XCTAssertThrowsError(try parse(input, type), type)
        }
        let subtitle = """
            WEBVTT

            NOTE a normal comment

            NOTEbook-1
            00:01.500 --> 00:03.500 align:start
            <v Teacher>Lesson 1</v>

            00:03.000 --> 00:04.000
            Next.
            """
        let rows = try parse(subtitle, "vtt")
        XCTAssertEqual(rows.map(\.start), [1.5, 3])
        XCTAssertEqual(rows.map(\.text), ["Lesson 1", "Next."])
        XCTAssertEqual(rows.first?.speaker, "Teacher")
        let lines = try parse("First page\n\n[00:03]\nSpeaker 2:\nOne\nTwo", "txt")
        XCTAssertEqual(lines.map(\.text), ["First page", "One\nTwo"])
        XCTAssertEqual(lines.last?.start, 3)
        XCTAssertEqual(lines.last?.speaker, "Speaker 2")
    }

    func testPassageWhitespaceIncludesUnicodeAndRejectsEmbeddedNulls() throws {
        for text in ["", " \t\r\n", "\u{00a0}\u{2003}\u{2028}\u{2029}\u{3000}", "\u{3000}e\u{301}\u{00a0}", "😀"] {
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if empty {
                XCTAssertThrowsError(try StudyPassage(text: text).validate())
            } else {
                XCTAssertNoThrow(try StudyPassage(text: text).validate())
            }
        }
        XCTAssertThrowsError(try StudyPassage(text: "first\0last").validate())
    }

    func testPageCollectorStopsAtTheSinglePassageAndDocumentBudget() throws {
        var rows = StudyPassageCollector()
        let page = String(repeating: "x", count: ContentPath.maxText)
        XCTAssertThrowsError(try rows.append(.init(text: page + "a", page: 1)))
        XCTAssertTrue(rows.passages.isEmpty)
        let first = StudyPassage(text: page, page: 1)
        try rows.append(first)
        XCTAssertThrowsError(try rows.append(.init(id: first.id, text: "duplicate", page: 2)))
        for index in 2...4 { try rows.append(.init(text: page, page: index)) }
        XCTAssertThrowsError(try rows.append(.init(text: "x", page: 5)))
        XCTAssertEqual(rows.passages.count, 4)
        XCTAssertEqual(rows.passages.last?.page, 4)
    }

    func testWordReadsVisibleRunsAndOnlyThePortableCompatibilityBranch() throws {
        let contents = """
            <w:p>
              <w:r><w:t>Visible </w:t></w:r>
              <w:r><w:rPr><w:vanish/></w:rPr><w:t>hidden</w:t></w:r>
              <w:r><w:rPr><w:webHidden w:val="1"/></w:rPr><w:t>private</w:t></w:r>
              <w:r><w:rPr><w:vanish w:val="0"/></w:rPr><w:t><![CDATA[速度 < v]]></w:t></w:r>
              <w:r><w:rPr><w:vanish w:val="false"/></w:rPr><w:tab/><w:t>kept</w:t></w:r>
              <w:del><w:r><w:t>deleted</w:t></w:r></w:del>
              <w:moveFrom><w:r><w:t>moved</w:t></w:r></w:moveFrom>
            </w:p>
            <mc:AlternateContent>
              <mc:Choice Requires="extra"><w:p><w:r><w:t>unsupported duplicate</w:t></w:r></w:p></mc:Choice>
              <mc:Fallback><w:p><w:r><w:t>fallback</w:t></w:r></w:p></mc:Fallback>
            </mc:AlternateContent>
            <w:tbl><w:tr><w:tc><w:p>
              <w:r><w:rPr><w:rPrChange><w:rPr><w:vanish/></w:rPr></w:rPrChange></w:rPr>
              <w:t>one</w:t><w:br/><w:t>two</w:t></w:r>
            </w:p></w:tc></w:tr></w:tbl>
            """
        let parsed = try StudyDocumentParser.parse(zip(contents), type: "docx")
        XCTAssertEqual(parsed.passages.map(\.text), ["Visible 速度 < v\tkept", "fallback", "one\ntwo"])
        let hidden = "<w:p><w:r><w:rPr><w:vanish/></w:rPr><w:t>private</w:t></w:r></w:p>"
        XCTAssertThrowsError(try StudyDocumentParser.parse(zip(hidden), type: "docx"))
        let deep = String(repeating: "<w:sdt>", count: 100) + contents + String(repeating: "</w:sdt>", count: 100)
        XCTAssertThrowsError(try StudyDocumentParser.parse(zip(deep), type: "docx"))
    }

    func testWordValidatesDeferredZIPMetadataAndNonzeroDataOffsets() throws {
        let content = "<w:p><w:r><w:t>Explicit</w:t></w:r></w:p>"
        for signature in [true, false] {
            let data = zip(content, descriptor: true, signature: signature)
            let offset = (Data([0, 1, 2]) + data).dropFirst(3)
            XCTAssertEqual(try StudyDocumentParser.parse(offset, type: "docx").passages.first?.text, "Explicit")
            let central = try XCTUnwrap(data.range(of: Data([0x50, 0x4b, 1, 2]))?.lowerBound)
            var mismatch = data
            mismatch[central - 1] ^= 1
            XCTAssertThrowsError(try StudyDocumentParser.parse(mismatch, type: "docx"))
        }
    }

    /// A single stored entry, with an optional ZIP data descriptor. No Office
    /// installation, filesystem traversal or externally sourced fixture.
    private func zip(_ contents: String, descriptor: Bool = false, signature: Bool = false) -> Data {
        let name = Data("word/document.xml".utf8)
        let body = Data(
            """
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" xmlns:extra="urn:extra">
            <w:body>\(contents)</w:body></w:document>
            """.utf8)
        var crc = UInt32.max
        for byte in body {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
        }
        let checksum = Int(~crc)
        var data = Data()
        func append(_ value: Int, _ width: Int = 2) {
            for index in 0..<width { data.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
        }
        func metadata() { append(checksum, 4); append(body.count, 4); append(body.count, 4) }
        func header() {
            append(20)
            append(descriptor ? 8 : 0)
            append(0)
            append(0, 4)
        }
        append(0x04034b50, 4)
        header()
        if descriptor { data.append(Data(repeating: 0, count: 12)) } else { metadata() }
        append(name.count)
        append(0)
        data.append(name)
        data.append(body)
        if descriptor {
            if signature { append(0x08074b50, 4) }
            metadata()
        }
        let start = data.count
        append(0x02014b50, 4)
        append(20)
        header()
        metadata()
        append(name.count)
        data.append(Data(repeating: 0, count: 16))
        data.append(name)
        let size = data.count - start
        append(0x06054b50, 4)
        append(0, 4)
        append(1)
        append(1)
        append(size, 4)
        append(start, 4)
        append(0)
        return data
    }
}
