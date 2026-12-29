import Foundation
import StudyCore
import XCTest

@testable import StudyStore

final class StudyRetrievalTests: XCTestCase {
    private func corpus(_ documents: [ClassroomDocument], cache: StudyRetrievalCache = .init()) throws
        -> StudyCorpus
    {
        var record = ClassroomRecord()
        record.documents = documents
        return StudyCorpus(catalog: try Catalog(files: [:]), classroom: record, cache: cache)
    }

    func testTranscriptLocationsSurviveBothRetrievalAndExcerptSampling() throws {
        let passage = StudyPassage(text: "Gradient.", start: 360_308.9, speaker: "Teacher")
        let doc = ClassroomDocument(title: "Lecture", kind: .transcript, passages: [passage])
        let source = try corpus([doc])
        XCTAssertEqual(passage.location, "100:05:08 · Teacher")
        XCTAssertEqual(try source.search("gradient", semantic: false).first?.citation.location, passage.location)
        XCTAssertEqual(try source.excerpts(scope: .document(doc.id)).sources.first?.location, passage.location)
    }

    func testUnquotedSearchTermsCanFindEvidenceJustPastTheFirstSnippet() throws {
        let original = String(repeating: "Study matter. ", count: 96) + "Acceleration changes velocity."
        XCTAssertTrue((1201...2399).contains(original.utf8.count))
        let page = StudyPassage(text: original, page: 17)
        let doc = ClassroomDocument(title: "Motion", kind: .pdf, passages: [page])
        let source = try corpus([doc])
        let first = try XCTUnwrap(try source.search("What is acceleration?", semantic: false).first)
        XCTAssertEqual(first.id, .passage(document: doc.id, id: page.id))
        XCTAssertEqual(first.citation.location, "第 17 页")
        XCTAssertTrue(first.citation.excerpt.contains("Acceleration changes velocity."))
        XCTAssertTrue(original.contains(first.citation.excerpt))
    }

    func testCachedFeaturesKeepExactSourceTextAndDoNotWidenSearchScope() throws {
        let cache = StudyRetrievalCache()
        let first = StudyPassage(text: "ＣＡＦÉ next to the train.", speaker: "Tutor")
        let second = StudyPassage(text: "Cafe\u{301} opposite the park.")
        var doc = ClassroomDocument(title: "Phrases", kind: .notes, passages: [first])
        let other = ClassroomDocument(title: "Vocabulary", kind: .notes, passages: [second])
        let old = try corpus([doc, other], cache: cache)
        let results = try old.search("cafe", semantic: false)
        XCTAssertEqual(results.map(\.citation.excerpt), [first.text, second.text])
        let firstMatch = try XCTUnwrap(results.first)
        XCTAssertEqual(try old.search("Café", scope: .document(doc.id), semantic: false).map(\.id), [firstMatch.id])
        XCTAssertTrue(try old.search("cafe\0", semantic: false).isEmpty)
        XCTAssertTrue(try old.search("cafe", limit: 0, semantic: false).isEmpty)
        doc.passages[0].text = "Different text after an edit."
        let fresh = try corpus([doc], cache: cache)
        XCTAssertTrue(try fresh.search("cafe", semantic: false).isEmpty)
        XCTAssertThrowsError(try fresh.search("cafe", scope: .document(other.id), semantic: false))
    }

    func testRecommendationsExcludeTheWholeOriginalAndDiversifyBeforeTruncation() throws {
        func lecture(_ title: String, _ count: Int) -> ClassroomDocument {
            .init(
                title: title, kind: .notes,
                passages: (0..<count).map { .init(text: "Kinematics chapter \($0)") })
        }
        let current = lecture("Velocity", 600)
        let repeated = lecture("Speed", 400)
        let last = lecture("Distance", 1)
        let source = try corpus([current, repeated, last])
        let hits = try source.search("kinematics", excludingDocument: current.id, limit: 5, semantic: false)
        XCTAssertEqual(
            hits.map(\.id),
            [
                .passage(document: repeated.id, id: repeated.passages[0].id),
                .passage(document: last.id, id: last.passages[0].id),
            ])
        // Ordinary full-text search intentionally keeps matching cues.
        XCTAssertEqual(try source.search("kinematics", limit: 5, semantic: false).count, 5)
    }
}
