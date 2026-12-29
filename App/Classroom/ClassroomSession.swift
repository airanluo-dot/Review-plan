import Foundation
import Observation
import StudyCore
import StudyStore

struct ClassroomImport: Identifiable {
    let id = UUID()
    var documents: [ClassroomDocument]
    var files: [LearningMediaImport] = []
    var original: ClassroomDocument?
}

struct ClassroomPreview: Identifiable {
    var id: UUID { result.id }
    let result: ClassroomResult
    let partial: Bool
    var existing = false
}

enum ClassroomSheet: Identifiable {
    case documents(ClassroomImport)
    case review(ClassroomPreview)
    case consent(StudyAIRequest, Bool)
    case speech(ClassroomDocument)
    case original(URL, URL)

    var id: String {
        switch self {
        case .documents(let item): "documents-" + item.id.uuidString
        case .review(let preview): "result-" + preview.id.uuidString
        case .consent(let plan, _): "approval-" + plan.id.uuidString
        case .speech(let doc): "speech-" + doc.id.uuidString
        case .original(let url, _): "original-" + url.lastPathComponent
        }
    }
}

/// Window-local work. A library switch cancels the task and invalidates all
/// callbacks and previews. It never transfers a prompt into the new library.
@MainActor @Observable
final class ClassroomSession {
    enum Selection: Hashable {
        case block(UUID)
        case document(UUID)
        case result(UUID)
    }

    private enum Action {
        case files([URL])
        case original(LearningMediaImport, Lesson?)
        case transcribe(ClassroomDocument, String, Bool)
        case analyze(ClassroomTask, StudySourceScope, String, StudyAIConfiguration?)
    }

    let retrieval = StudyRetrievalCache()
    var selection: Selection?
    var selectedPassage: UUID?
    var sheet: ClassroomSheet?
    var question = ""
    var useModel = false
    var search = ""
    var matches = [StudyMatch]()
    var searching = false
    var entireLibrary = false
    var message: String?
    private(set) var activity: String?
    private(set) var fraction: Double?
    private(set) var failure: String?
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var last: Action?

    var hasUnfinishedWork: Bool {
        if activity != nil { return true }
        switch sheet {
        case .documents, .review, .consent: return true
        default: return false
        }
    }

    var canRetry: Bool { last != nil && activity == nil }
    var selectedDocumentID: UUID? {
        if case .document(let id) = selection { return id }
        return nil
    }

    var scope: StudySourceScope? {
        switch selection {
        case .block(let id): return .block(id)
        case .document(let id): return .document(id)
        default: return nil
        }
    }

    func focus(_ target: UUID?, session: Session) {
        guard let target else {
            if selection == nil {
                if let doc = session.learning.classroom.documents.first {
                    selection = .document(doc.id)
                } else if let block = session.block {
                    selection = .block(block.id)
                }
            }
            return
        }
        let data = session.learning.classroom
        if data.documents.contains(where: { $0.id == target }) {
            select(.document(target))
        } else if let doc = data.documents.first(where: { $0.passages.contains { $0.id == target } }) {
            select(.document(doc.id))
            selectedPassage = target
        } else if let saved = data.results.first(where: {
            $0.id == target || $0.suggestions.contains(where: { $0.id == target })
        }) {
            select(.result(saved.id))
        } else if session.catalog?.roles[target] == "block" {
            select(.block(target))
        } else {
            message = "这个关联目标已移除，原记录仍保留。"
        }
    }

    func select(_ target: Selection) {
        if selection != target { selectedPassage = nil }
        selection = target
        search = ""
    }

    func open(_ citation: StudyCitation, in session: Session) {
        guard let catalog = session.catalog,
            let text = citation.resolve(in: catalog, classroom: session.learning.classroom)
        else { message = "原资料已移除。仍可在结果中查看当时引用的片段。"; return }
        let changed = text.range(of: citation.excerpt, options: .literal) == nil
        switch citation.source {
        case .block(let id):
            session.openStudySource(id)
            if changed { session.notice = "该内容块在引用后有修改，当前显示最新原文。" }
        case .passage(let document, let id):
            select(.document(document))
            selectedPassage = id
            if changed { message = "原段落在引用后有修改，当前显示最新原文。" }
        }
    }

    func importFiles(_ urls: [URL], session: Session) {
        guard !urls.isEmpty else { return }
        guard urls.count <= 40 else { message = "请分批导入，每批最多 40 份原件。"; return }
        start(.files(urls), session: session)
    }

    func importOriginal(_ file: LearningMediaImport, lesson: Lesson?, session: Session) {
        start(.original(file, lesson), session: session)
    }

    func transcribe(_ document: ClassroomDocument, locale: String, install: Bool, session: Session) {
        sheet = nil
        start(.transcribe(document, locale, install), session: session)
    }

    func analyze(_ task: ClassroomTask, selected scope: StudySourceScope, session: Session) {
        let config = useModel ? StudyModelPreferences.shared.active : nil
        let question = task == .question ? self.question : ""
        start(.analyze(task, scope, question, config), session: session)
    }

    func regenerate(_ result: ClassroomResult, in session: Session) {
        if result.task == .question { question = result.question }
        analyze(result.task, selected: .quoted(result.suggestions.flatMap(\.citations)), session: session)
    }

    func retry(_ session: Session) {
        guard let last else { return }
        if case .analyze(let task, let scope, let question, _) = last {
            let config = useModel ? StudyModelPreferences.shared.active : nil
            start(.analyze(task, scope, question, config), session: session)
        } else {
            start(last, session: session)
        }
    }

    func presentDraft(_ draft: ClassroomSheet) {
        guard operation == nil, sheet == nil else { return }
        clearFeedback()
        sheet = draft
    }

    func showOriginal(_ media: LearningMedia, of document: ClassroomDocument, in session: Session) {
        guard let library = session.library, operation == nil, sheet == nil else { return }
        last = nil
        let id = begin("正在核对私人原件…")
        operation = Task {
            do {
                let url = try await session.learningMediaURL(media.id)
                try Task.checkCancellation()
                guard id == runID, session.classroom === self else { return }
                finish(id)
                guard sheet == nil, session.library === library, selectedDocumentID == document.id,
                    session.learning.classroom.documents.contains(document)
                else { return }
                sheet = .original(url, library.home)
            } catch { finish(id, error: error) }
        }
    }

    func cancelAll() {
        runID = nil
        operation?.cancel()
        operation = nil
        activity = nil
        fraction = nil
        sheet = nil
        last = nil
        failure = nil
    }

    func cancel() {
        operation?.cancel()
        runID = nil
        operation = nil
        activity = nil
        fraction = nil
        failure = "已取消，未写入整理结果。"
    }

    func clearFeedback() {
        failure = nil
        message = nil
        if operation == nil { last = nil }
    }

    private func begin(_ title: String) -> UUID {
        let id = UUID()
        runID = id
        activity = title
        message = nil
        fraction = nil
        failure = nil
        return id
    }

    private func finish(_ id: UUID, error: Error? = nil) {
        guard id == runID else { return }
        activity = nil
        fraction = nil
        operation = nil
        runID = nil
        if let error {
            if error is CancellationError {
                failure = "已取消，未采用任何结果。"
            } else if error is ContentError || error is StudyAIError {
                failure = error.localizedDescription
            } else {
                failure = "无法完成处理，请检查文件格式、访问权限与可用的系统语言资源。"
            }
        }
    }

    private func progress(_ id: UUID, position: Int = 0, count: Int = 1) -> NativeStudyImport.Progress {
        { [weak self] done, total in
            Task { @MainActor in
                guard let self, id == self.runID else { return }
                let part = min(1, max(0, Double(done) / Double(max(1, total))))
                self.fraction = (Double(position) + part) / Double(count)
            }
        }
    }

    private func start(_ action: Action, session: Session) {
        guard operation == nil, sheet == nil, let original = session.snapshot else { return }
        last = action
        let id = begin("正在准备资料…")
        operation = Task {
            do {
                let output: ClassroomSheet
                switch action {
                case .original(let file, let lesson):
                    activity = "正在本机提取附件文字…"
                    let report = progress(id)
                    let work = Task.detached(priority: .userInitiated) {
                        try NativeStudyImport.read(file, progress: report)
                    }
                    let parsed = try await withTaskCancellationHandler(
                        operation: { try await work.value }, onCancel: { work.cancel() })
                    let document = ClassroomDocument(
                        title: (file.media.name as NSString).deletingPathExtension, kind: parsed.kind,
                        passages: parsed.passages, mediaID: file.media.id, lessonID: lesson?.id,
                        courseID: lesson?.course.id)
                    output = .documents(.init(documents: [document], files: [file]))
                case .files(let urls):
                    var imported = ClassroomImport(documents: [])
                    var totalBytes = 0
                    var totalPassages = 0
                    let lesson = session.lesson
                    for (index, url) in urls.enumerated() {
                        try Task.checkCancellation()
                        activity = "读取第 \(index + 1) 份，共 \(urls.count) 份"
                        let report = progress(id, position: index, count: urls.count)
                        let work = Task.detached(priority: .userInitiated) {
                            let file = try LearningMediaImport.prepare(url)
                            let parsed = try NativeStudyImport.read(file, progress: report)
                            let document = ClassroomDocument(
                                title: url.deletingPathExtension().lastPathComponent, kind: parsed.kind,
                                passages: parsed.passages, mediaID: file.media.id,
                                lessonID: lesson?.id, courseID: lesson?.course.id)
                            try document.validate()
                            let bytes = document.passages.reduce(0) {
                                $0 + $1.text.utf8.count + ($1.speaker?.utf8.count ?? 0)
                            }
                            return (file, document, bytes)
                        }
                        let (file, document, bytes) = try await withTaskCancellationHandler(
                            operation: { try await work.value }, onCancel: { work.cancel() })
                        try Task.checkCancellation()
                        totalBytes += bytes
                        totalPassages += document.passages.count
                        guard totalBytes <= 64 << 20, totalPassages <= 150_000 else {
                            throw ContentError("课堂资料", "每批识别文字最多 64 MiB、十五万段，请分批导入。")
                        }
                        imported.files.append(file)
                        imported.documents.append(document)
                    }
                    output = .documents(imported)
                case .transcribe(let document, let locale, let install):
                    guard let media = document.mediaID else { throw StudyAIError.empty }
                    activity = "正在准备本机语音识别…"
                    let url = try await session.learningMediaURL(media)
                    try Task.checkCancellation()
                    activity = "正在本机转录…"
                    var revised = document
                    revised.passages = try await NativeStudyImport.transcribe(
                        url, locale: Locale(identifier: locale), allowAssetDownload: install, progress: progress(id)
                    )
                    output = .documents(.init(documents: [revised], original: document))
                case .analyze(let task, let scope, let question, let config):
                    activity = "定位原文与相关片段…"
                    let corpus = StudyCorpus(
                        catalog: original.catalog, classroom: original.learning.classroom, cache: retrieval)
                    let work = Task.detached(priority: .userInitiated) {
                        let context = try corpus.context(
                            for: task, scope: scope, question: question, limit: config?.contextCharacters ?? 24_000)
                        if let config {
                            let request = try StudyAIRequest(
                                configuration: config, task: task, question: question, sources: context.sources)
                            return ClassroomSheet.consent(request, context.truncated)
                        }
                        let result = try LocalStudyAssistant.generate(
                            task: task, question: question, context: context)
                        return ClassroomSheet.review(.init(result: result, partial: context.truncated))
                    }
                    output = try await withTaskCancellationHandler(
                        operation: { try await work.value }, onCancel: { work.cancel() })
                }
                try Task.checkCancellation()
                guard runID == id, session.classroom === self else { return }
                finish(id)
                guard sheet == nil else {
                    failure = "当前有尚未完成的编辑。完成后可以重试。"
                    return
                }
                if case .documents = output { last = nil }
                if case .consent(let plan, let partial) = output, plan.endpoint.isLocal {
                    send(plan, partial: partial, approved: nil, session: session)
                } else {
                    sheet = output
                }
            } catch { finish(id, error: error) }
        }
    }

    func approve(_ request: StudyAIRequest, sending delivery: StudyAIRequest, session: Session) {
        guard case .consent(let visible, let partial) = sheet, visible.id == request.id,
            delivery.configuration == request.configuration, delivery.task == request.task,
            delivery.question == request.question, delivery.sources.allSatisfy(request.sources.contains)
        else { return }
        sheet = nil
        send(
            delivery, partial: partial || delivery.sources.count != request.sources.count,
            approved: delivery.id, session: session)
    }

    private func send(_ request: StudyAIRequest, partial: Bool, approved: UUID?, session: Session) {
        guard operation == nil, session.classroom === self else { return }
        last = .analyze(request.task, .quoted(request.sources), request.question, request.configuration)
        let id = begin(request.endpoint.isLocal ? "本机模型正在处理…" : "正在等待已确认的模型服务…")
        operation = Task {
            do {
                guard StudyModelPreferences.shared.active == request.configuration else {
                    throw StudyAIError.configuration
                }
                let key = try await Task.detached {
                    try StudyAIKeychain.read(request.endpoint)
                }.value
                try Task.checkCancellation()
                guard StudyModelPreferences.shared.active == request.configuration else {
                    throw StudyAIError.configuration
                }
                let result = try await StudyAIService().generate(request, confirmedRequestID: approved, apiKey: key)
                try Task.checkCancellation()
                guard runID == id, session.classroom === self else { return }
                finish(id)
                guard sheet == nil else {
                    failure = "当前有尚未完成的编辑。完成后可以重试。"
                    return
                }
                sheet = .review(.init(result: result, partial: partial))
            } catch { finish(id, error: error) }
        }
    }
}
