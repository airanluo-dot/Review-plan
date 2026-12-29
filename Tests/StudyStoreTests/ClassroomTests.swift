import Foundation
import StudyCore
import XCTest

@testable import StudyStore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private actor StudyWireProbe: CloudWire {
    private var calls = [URLRequest]()
    private let status: Int
    private let reply: Data

    init(_ reply: Data, status: Int = 200) {
        self.reply = reply
        self.status = status
    }

    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        guard upload == nil, case .bytes(let limit) = sink,
            limit == (request.httpMethod == "GET" ? 512 << 10 : 2 << 20)
        else { throw StudyAIError.network }
        calls.append(request)
        return .init(status: status, headers: [:], data: reply)
    }

    func requests() -> [URLRequest] { calls }
}

final class ClassroomTests: LibraryCase {
    func testPlaudMultilineTextAndTimecodesAreNotCalendarDates() throws {
        let lines = """
            Geometry

            [00:00:01] Speaker 1: The slope of a line
            is its rise over run.
            00:01:04.50 说话人 2：请提交作业。
            """
        let lecture = try StudyDocumentParser.parse(Data(lines.utf8), type: "txt")
        XCTAssertEqual(lecture.kind, .transcript)
        XCTAssertEqual(lecture.passages.map(\.start), [nil, 1, 64.5])
        XCTAssertEqual(lecture.passages[1].speaker, "Speaker 1")
        XCTAssertTrue(lecture.passages[1].text.contains("\nis its"))
        XCTAssertEqual(lecture.passages[2].speaker, "说话人 2")
        let contents = #"{"data":{"segments":[{"speaker":"B","start_ms":1400,"end_ms":5500,"text":"Velocity."}]}}"#
        let json = try StudyDocumentParser.parse(Data(contents.utf8), type: "json")
        XCTAssertEqual(json.passages.first?.start, 1.4)
        XCTAssertEqual(json.passages.first?.end, 5.5)
        let csv = "\u{feff}speaker,start,end,text\r\nTeacher,00:02,00:09,\"A, B\r\nand C\"\r\n"
        let table = try StudyDocumentParser.parse(Data(csv.utf8), type: "csv")
        XCTAssertEqual(table.passages.first?.start, 2)
        XCTAssertEqual(table.passages.first?.text, "A, B\r\nand C")
        let vtt = "WEBVTT\n\n00:09.300 --> 00:10.600 line:80%\n<v Amy>Hello</v>\n\n"
        let video = try StudyDocumentParser.parse(Data(vtt.utf8), type: "vtt")
        XCTAssertEqual(video.passages.first?.speaker, "Amy")
        XCTAssertEqual(video.passages.first?.text, "Hello")
        let srt = "1\r\n00:00:00,000 --> 00:00:05,000\r\nFirst line.\r\nSecond.\r\n"
        let split = try StudyDocumentParser.parse(Data(srt.utf8), type: "srt")
        XCTAssertEqual(split.passages.first?.end, 5)
        let utf16 = try XCTUnwrap("第一章\n\n复习".data(using: .utf16))
        XCTAssertEqual(try StudyDocumentParser.parse(utf16, type: "md").passages.count, 2)
        for (ext, invalid) in [
            ("srt", "1\n00:08 --> 00:04\nImpossible"), ("vtt", "00:00 --> 01:80\nUnknown"),
            ("json", #"[{"text":"x","text":"y"}]"#), ("json", #"[{"text":"x","start":-1}]"#),
            ("csv", "start,text,text\n1,a,b"), ("csv", "foo,bar\nnot,well,formed"),
            ("md", "\u{0}"), ("txt", ""), ("html", "not supported"),
        ] {
            XCTAssertThrowsError(try StudyDocumentParser.parse(Data(invalid.utf8), type: ext))
        }
    }

    func testWordBodyOnlyWithDeflateAndStoredFilesAndRejectsBadArchives() throws {
        for encoded in [
            "UEsDBBQAAAAAAEuMnV2S7s9U5gAAAOYAAAARAAAAd29yZC9kb2N1bWVudC54bWw8dzpkb2N1bWVudCB4bWxuczp3PSJodHRwOi8vc2NoZW1hcy5vcGVueG1sZm9ybWF0cy5vcmcvd29yZHByb2Nlc3NpbmdtbC8yMDA2L21haW4iPjx3OmJvZHk+PHc6cD48dzpyPjx3OnQ+Rmlyc3QgJmFtcDsgc2Vjb25kPC93OnQ+PC93OnI+PC93OnA+PHc6cD48dzpyPjx3OnQ+6YCf5bqmPC93OnQ+PHc6dGFiLz48dzp0PnZlbG9jaXR5PC93OnQ+PC93OnI+PC93OnA+PC93OmJvZHk+PC93OmRvY3VtZW50PlBLAQIUAxQAAAAAAEuMnV2S7s9U5gAAAOYAAAARAAAAAAAAAAAAAACAAQAAAAB3b3JkL2RvY3VtZW50LnhtbFBLBQYAAAAAAQABAD8AAAAVAQAAAAA=",
            "UEsDBBQAAAAIAEuMnV2S7s9UnQAAAOYAAAARAAAAd29yZC9kb2N1bWVudC54bWxtjz0OwjAMha9SdWDEFQNDKB25R5qENlITR3ZK6MZN2DgE92HgFjT8CAmxfE/2s5/lOgmNanTGx+LoBs8ibcs+xiAAWPXGSV5iMH729khOxrmkDhKSDoTKMFvfuQFWVbUGJ60vmzqJFvWUNWRQRmx2ljgWC+nCpmCj0Osacj+Tngy/K/fT+Xa9vMdmyBZexsEMqGyc/iTA5zp8P2seUEsBAhQDFAAAAAgAS4ydXZLuz1SdAAAA5gAAABEAAAAAAAAAAAAAAIABAAAAAHdvcmQvZG9jdW1lbnQueG1sUEsFBgAAAAABAAEAPwAAAMwAAAAAAA==",
        ] {
            let file = try XCTUnwrap(Data(base64Encoded: encoded))
            let result = try StudyDocumentParser.parse(file, type: "docx")
            XCTAssertEqual(result.passages.map(\.text), ["First & second", "速度\tvelocity"])
            XCTAssertThrowsError(try StudyDocumentParser.parse(Data(file.prefix(file.count - 2)), type: "docx"))
            var damaged = file
            damaged[50] ^= 16
            XCTAssertThrowsError(try StudyDocumentParser.parse(damaged, type: "docx"))
            var excessive = file
            let offset = try XCTUnwrap(file.range(of: Data([0x50, 0x4b, 0x01, 0x02]))).lowerBound
            excessive[offset + 27] = 127
            XCTAssertThrowsError(try StudyDocumentParser.parse(excessive, type: "docx"))
        }
        let dtd = try XCTUnwrap(
            Data(
                base64Encoded:
                    "UEsDBBQAAAAIAEuMnV2gdR75wwAAAA0BAAARAAAAd29yZC9kb2N1bWVudC54bWxtjzsOwjAMhq8SOjBixMBQQhceEgswdKkQQ5qGUtHEURIo3bgJG4fgPgzcgoaHkBDLZ9m//dumrfFiFCfLCRFHJnUpyIq2JvN4FicEdyRgKQ+idUSrMEO+l0I5cpSlsmE1DLbO6RDA8q2QzHZQC9VoGzSSuSY1OVRoMm2QC2sLlcsSet1uHyQrVOAtU8xqH7WH8XDRtDDWkXZzy4BYwVFlFHzd0zypf0fup/Ptenm3NWApvISDKJEXrv7jAJ/t8P0segBQSwECFAMUAAAACABLjJ1doHUe+cMAAAANAQAAEQAAAAAAAAAAAAAAgAEAAAAAd29yZC9kb2N1bWVudC54bWxQSwUGAAAAAAEAAQA/AAAA8gAAAAAA"
            ))
        XCTAssertThrowsError(try StudyDocumentParser.parse(dtd, type: "docx"))
        XCTAssertThrowsError(try StudyDocumentParser.parse(Data(repeating: 0xff, count: 100), type: "docx"))
    }

    func testLocalSuggestionsAndImmutableSourcesReachExistingWorkspacesInOneUndo() async throws {
        let initial = try await seed()
        let blockID = try XCTUnwrap(initial.index.search("通勤").first?.blockID)
        var study = initial.learning
        let document = ClassroomDocument(
            title: "Synthetic physics", kind: .notes,
            passages: [
                .init(text: "定义：速度是每秒的位置变化。作业：提交第六题。"),
                .init(text: "Velocity means displacement divided by time.", page: 4),
            ], sourceBlockID: blockID)
        study.classroom.documents.append(document)
        let school = AcademicSchool(title: "Test school")
        let term = AcademicTerm(
            schoolID: school.id, title: "Spring", start: Date(), end: Date().addingTimeInterval(86_400))
        let course = AcademicCourse(termID: term.id, title: "Physics")
        study.academics.schools = [school]
        study.academics.terms = [term]
        study.academics.courses = [course]
        let prepared = try await library.saveLearning(study, from: initial, title: "导入私人资料")
        let corpus = StudyCorpus(catalog: initial.catalog, classroom: study.classroom)
        let context = try corpus.context(for: .organize, scope: .document(document.id), question: "")
        let result = try LocalStudyAssistant.generate(task: .organize, context: context)
        XCTAssertTrue(result.suggestions.contains { $0.kind == .card })
        XCTAssertTrue(result.suggestions.contains { $0.kind == .word })
        XCTAssertTrue(result.suggestions.contains { $0.kind == .homework })
        let lookup = try corpus.search("velocity", semantic: false)
        XCTAssertEqual(lookup.first?.citation.source, .passage(document: document.id, id: document.passages[1].id))
        XCTAssertEqual(lookup.first?.citation.location, "第 4 页")
        let question = try corpus.context(for: .question, scope: .library, question: "速度")
        let answer = try LocalStudyAssistant.generate(task: .question, question: "速度", context: question)
        XCTAssertFalse(answer.suggestions.isEmpty)
        XCTAssertThrowsError(try corpus.excerpts(scope: .library))
        var targets = StudyDestinations()
        targets.courseID = course.id
        try study.accept(result, into: targets, catalog: initial.catalog)
        XCTAssertThrowsError(try study.accept(result, into: targets, catalog: initial.catalog))
        let committed = try await library.saveLearning(study, from: prepared, title: "采用整理结果")
        XCTAssertEqual(committed.learning.academics.assessments.first?.blockID, blockID)
        XCTAssertFalse(committed.learning.academics.topics.isEmpty)
        XCTAssertFalse(committed.learning.cards.isEmpty)
        XCTAssertFalse(committed.learning.english.words.isEmpty)
        let reverted = try await library.undo(XCTUnwrap(committed.point))
        XCTAssertEqual(reverted.learning, prepared.learning)
        var stale = prepared.learning
        stale.classroom.documents[0].passages[0].text = "Edited"
        let original = stale
        XCTAssertThrowsError(try stale.accept(result, into: targets, catalog: initial.catalog))
        XCTAssertEqual(stale, original)
    }

    func testNoModelRequestWithoutExactConsentAndNoHiddenPrivateMetadata() async throws {
        for address in [
            "http://remote.example", "http://127.0.0.1.example", "https://name:pass@host",
            "http://host@127.0.0.1", "file:///Users", "https://host?key=secret", "https://host#fragment",
            "http://localhost./", "http://0.0.0.0", "https://host/a/../v1", "http://[::1]:99999",
        ] {
            XCTAssertThrowsError(try StudyAIEndpoint(address), address)
        }
        XCTAssertTrue(try StudyAIEndpoint("http://localhost:1234/v1").isLocal)
        XCTAssertTrue(try StudyAIEndpoint("http://[::1]:1234/v1").isLocal)
        XCTAssertFalse(try StudyAIEndpoint("https://127.0.0.1.example").isLocal)
        let wire = StudyWireProbe(
            try response(#"{"items":[{"kind":"answer","prompt":"unrelated","answer":"four","sources":[1]}]}"#))
        let service = StudyAIService(transport: wire)
        let plan = try request()
        let url = "https://model.example/v1/chat/completions"
        XCTAssertEqual(plan.endpoint.url.absoluteString, url)
        XCTAssertFalse(plan.preview.contains("PRIVATE_PATH"))
        XCTAssertFalse(plan.preview.contains("SAMPLE_API_KEY"))
        XCTAssertFalse(plan.preview.contains("UNSELECTED_NOTE"))
        XCTAssertTrue(plan.preview.contains("Two plus two"))
        await expectFailure { _ = try await service.generate(plan) }
        await expectFailure { _ = try await service.generate(plan, confirmedRequestID: UUID()) }
        let empty = await wire.requests()
        XCTAssertEqual(empty.count, 0)
        let answer = try await service.generate(plan, confirmedRequestID: plan.id, apiKey: "SAMPLE_API_KEY")
        XCTAssertEqual(answer.suggestions.first?.prompt, "What is 2 + 2?")
        XCTAssertEqual(answer.suggestions.first?.citations, plan.sources)
        await expectFailure { _ = try await service.generate(plan, confirmedRequestID: plan.id) }
        let requests = await wire.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url?.absoluteString, url)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer SAMPLE_API_KEY")
        XCTAssertEqual(requests[0].httpBody, Data(plan.preview.utf8))
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Cookie"))
    }

    func testRejectsInventedCitationsWrongTaskDuplicateKeysAndRedactsProviderErrors() async throws {
        let plan = try request()
        for invalid in [
            #"{"items":[{"kind":"answer","prompt":"x","answer":"y","sources":[2]}]}"#,
            #"{"items":[{"kind":"word","prompt":"x","answer":"y","sources":[1]}]}"#,
            #"{"items":[{"kind":"answer","prompt":"x","answer":"y","sources":[]}]}"#,
            #"{"items":[],"items":[{"kind":"answer","prompt":"x","answer":"y","sources":[1]}]}"#,
            "No JSON",
        ] {
            let data = try response(invalid)
            XCTAssertThrowsError(try StudyAIService.parse(data, plan: plan))
        }
        let wire = StudyWireProbe(Data("PRIVATE RESPONSE".utf8), status: 401)
        let local = try request("http://127.0.0.1:1234")
        do {
            _ = try await StudyAIService(transport: wire).generate(local)
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? StudyAIError, .status(401))
            XCTAssertFalse(error.localizedDescription.contains("PRIVATE"))
        }
        XCTAssertThrowsError(try StudyAIConfiguration().endpoint())
        XCTAssertThrowsError(try StudyAIService.checkKey("abc\r\nabc"))
    }

    private func request(_ address: String = "https://model.example/v1") throws -> StudyAIRequest {
        var configuration = StudyAIConfiguration()
        configuration.model = "test-model"
        configuration.address = address
        let reference = StudyCitation(
            source: .block(UUID()), title: "PRIVATE_PATH", excerpt: "Two plus two is four.")
        return try StudyAIRequest(
            configuration: configuration, task: .question, question: "What is 2 + 2?", sources: [reference])
    }

    private func response(_ payload: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": payload]]]])
    }
}

extension ClassroomTests {
    func testRemovingEvidenceRenumbersSourcesAndRequiresApprovalForTheNewBody() async throws {
        let first = try request()
        let other = StudyCitation(source: .block(UUID()), title: "private filename", excerpt: "Not shared today")
        let previous = try StudyAIRequest(
            configuration: first.configuration, task: .question, question: first.question,
            sources: [other] + first.sources)
        let selected = try previous.keeping(IndexSet(integer: 1))
        XCTAssertNotEqual(previous.id, selected.id)
        XCTAssertFalse(selected.preview.contains(other.excerpt))
        XCTAssertEqual(selected.preview, first.preview)
        XCTAssertThrowsError(try previous.keeping(IndexSet()))
        XCTAssertThrowsError(try previous.keeping(IndexSet(integer: 9)))
        let wire = StudyWireProbe(
            try response(#"{"items":[{"kind":"answer","prompt":"q","answer":"four","sources":[1]}]}"#))
        let model = StudyAIService(transport: wire)
        await expectFailure { _ = try await model.generate(selected, confirmedRequestID: previous.id) }
        let answer = try await model.generate(selected, confirmedRequestID: selected.id)
        XCTAssertEqual(answer.suggestions.first?.citations, first.sources)
        let calls = await wire.requests()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.httpBody, Data(selected.preview.utf8))
    }

    func testPassageScopeAndSamplingNeverIncludeAnotherDocument() throws {
        let passages = (0..<100).map { StudyPassage(text: "Line \($0) of the selected lecture.") }
        let lesson = ClassroomDocument(title: "Lecture", kind: .notes, passages: passages)
        let other = ClassroomDocument(title: "Other", kind: .notes, passages: [.init(text: "NEVER_SHARE")])
        var classroom = ClassroomRecord()
        classroom.documents = [lesson, other]
        let corpus = StudyCorpus(catalog: try Catalog(files: [:]), classroom: classroom)
        let partial = try corpus.excerpts(scope: .document(lesson.id), limit: 1024)
        XCTAssertTrue(partial.truncated)
        XCTAssertEqual(partial.sources.first?.excerpt, passages.first?.text)
        XCTAssertEqual(partial.sources.last?.excerpt, passages.last?.text)
        XCTAssertFalse(partial.sources.contains { $0.excerpt.contains("NEVER_SHARE") })
        let part = try corpus.excerpts(scope: .passage(document: lesson.id, id: passages[33].id))
        XCTAssertEqual(part.sources.map(\.excerpt), [passages[33].text])
        XCTAssertThrowsError(try corpus.excerpts(scope: .passage(document: other.id, id: passages[33].id)))
    }
}

extension ClassroomTests {
    func testRegenerationCannotExpandASingleCitationToOtherParagraphsOrTheWholeLibrary() throws {
        let referenced = StudyPassage(text: "Only this sentence. Do not send the last one.")
        let unselected = StudyPassage(text: "Do not send this sentence.")
        var data = ClassroomRecord()
        let document = ClassroomDocument(title: "Lecture", kind: .notes, passages: [referenced, unselected])
        data.documents = [document]
        let source = StudyCitation(
            source: .passage(document: document.id, id: referenced.id),
            title: "Synthetic", excerpt: "Only this sentence.")
        let catalog = try Catalog(files: [:])
        for task in [ClassroomTask.summary, .question, .cards] {
            let context = try StudyCorpus(catalog: catalog, classroom: data).context(
                for: task, scope: .quoted([source, source]), question: "sentence")
            XCTAssertEqual(context.sources, [source])
            XCTAssertFalse(context.sources[0].excerpt.contains("Do not send"))
        }
        data.documents[0].passages[0].text = "Edited."
        XCTAssertThrowsError(
            try StudyCorpus(catalog: catalog, classroom: data)
                .context(for: .summary, scope: .quoted([source]), question: ""))
    }
}

extension ClassroomTests {
    func testOnlyAnExplicitDeadlineWithZoneCanPrefillTheAssignment() throws {
        let value = try XCTUnwrap(LocalStudyAssistant.explicitDeadline(in: "作业截止时间为 2027-03-02 15:05:00+08:00"))
        XCTAssertEqual(value, ISO8601DateFormatter().date(from: "2027-03-02T07:05:00Z"))
        for text in [
            "作业下周一提交", "Due 2027-02-29T15:05:00Z", "Due 2027-03-02", "Due 2027-03-02T15:05:00",
            "Class begins 2027-03-02T15:05:00Z", "Due 2027-03-02T15:05:00Z; deadline 2027-03-03T01:00:00Z",
        ] {
            XCTAssertNil(LocalStudyAssistant.explicitDeadline(in: text), text)
        }
    }
}

extension ClassroomTests {
    func testModelListOnlyQueriesLoopbackAndNeverIncludesStudyContent() async throws {
        let wire = StudyWireProbe(Data(#"{"data":[{"id":"one"},{"id":"two"},{"id":"one"}]}"#.utf8))
        let service = StudyAIService(transport: wire)
        let origin = try StudyAIEndpoint("http://localhost:1234/v1")
        let remote = try StudyAIEndpoint("https://api.example/v1")
        await expectFailure { _ = try await service.localModels(at: remote) }
        let list = try await service.localModels(at: origin)
        XCTAssertEqual(list, ["one", "two"])
        let calls = await wire.requests()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.url?.absoluteString, "http://127.0.0.1:1234/v1/models")
        XCTAssertEqual(calls.first?.httpMethod, "GET")
        XCTAssertNil(calls.first?.httpBody)
        XCTAssertNil(calls.first?.value(forHTTPHeaderField: "Authorization"))
        let invalid = StudyWireProbe(Data(#"{"data":[{"id":"bad\nmodel"}]}"#.utf8))
        await expectFailure { _ = try await StudyAIService(transport: invalid).localModels(at: origin) }
    }
}
