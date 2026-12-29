import StudyCore
import StudyStore
import SwiftUI

struct QuickFind: View {
    let session: Session
    @State private var text = ""
    @State private var rows = [Row]()
    @State private var selected: String?
    @State private var searching = false
    @FocusState private var focused: Bool

    private enum Destination: Sendable {
        case workspace(LearningArea)
        case review
        case hit(SearchHit)
        case study(LearningSearchItem)
        case attachment(String)
    }

    private struct Row: Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let destination: Destination
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("查找课次、附件、词汇、题目或学习记录", text: $text)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .accessibilityIdentifier("quickFind.query")
                    .onSubmit { open() }
                    .onKeyPress(.downArrow) {
                        move(1); return .handled
                    }
                    .onKeyPress(.upArrow) {
                        move(-1); return .handled
                    }
                if searching { ProgressView().controlSize(.small) }
            }.padding(18)
            Divider()
            ScrollViewReader { reader in
                List(rows, selection: $selected) { row in
                    HStack(spacing: 12) {
                        Image(systemName: row.symbol).font(.title3).foregroundStyle(.secondary)
                            .frame(width: 23).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title).lineLimit(1)
                            if !row.detail.isEmpty {
                                Text(row.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                    .tag(row.id).id(row.id)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { open(row) })
                }
                .listStyle(.inset)
                .onChange(of: selected) { _, id in if let id { reader.scrollTo(id) } }
                .overlay {
                    if rows.isEmpty, !searching {
                        ContentUnavailableView("没有找到相关内容", systemImage: "magnifyingglass")
                    }
                }
            }
            Divider()
            HStack {
                Text("↑ ↓ 选择，回车打开").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("打开") { open() }.keyboardShortcut(.defaultAction).disabled(selected == nil || searching)
            }.padding(14)
        }
        .frame(minWidth: 470, idealWidth: 580, minHeight: 340, idealHeight: 425)
        .onAppear { focused = true }
        .task(id: text) { await load() }
    }

    private func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selected } ?? 0
        selected = rows[min(rows.count - 1, max(0, current + delta))].id
    }

    private func open(_ row: Row? = nil) {
        guard !searching, let row = row ?? rows.first(where: { $0.id == selected }) else { return }
        session.panel = nil
        switch row.destination {
        case .workspace(let area): session.showStudy(area)
        case .hit(let hit):
            session.showReading()
            session.query = ""
            if let lesson = session.catalog?.lessons.first(where: { $0.id == hit.lessonID }) {
                session.scope = lesson.isInbox ? .inbox : .course(lesson.course.id)
                session.select([lesson.id], hit: hit)
            }
        case .study(let item): session.openLearningHit(item)
        case .review:
            Task { @MainActor in
                await Task.yield(); session.panel = .review(nil)
            }
        case .attachment(let path): session.showAttachment(path)
        }
    }

    private func load() async {
        guard let snapshot = session.snapshot else { return }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searching = true
        selected = nil
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            let personal = session.personal, cache = session.learningSearch
            let task = Task.detached(priority: .userInitiated) {
                let learning = try await cache.search(query, in: snapshot, personal: personal, limit: 40)
                return try Self.matches(query, in: snapshot, privateHits: learning)
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            rows = result
            selected = result.first?.id
            searching = false
        } catch is CancellationError {} catch {
            rows = []
            searching = false
        }
    }

    nonisolated private static func matches(
        _ query: String, in snapshot: Snapshot, privateHits: [LearningSearchItem]
    ) throws -> [Row] {
        var result = [Row]()
        for area in LearningArea.allCases where query.isEmpty || area.workspaceName.localizedStandardContains(query)
        {
            result.append(
                .init(
                    id: area.id, title: area.workspaceName, detail: "⌘" + String(area.shortcut),
                    symbol: area.symbol, destination: .workspace(area)))
        }
        if query.isEmpty || "今日复习".localizedStandardContains(query) {
            result.append(
                .init(
                    id: "review", title: "今日复习", detail: "⌘2",
                    symbol: "calendar.badge.checkmark", destination: .review))
        }
        guard !query.isEmpty else { return result }
        for hit in snapshot.index.search(query, limit: 40) {
            result.append(
                .init(
                    id: "lesson-" + hit.id.uuidString, title: hit.title,
                    detail: hit.context + "　" + hit.excerpt, symbol: "doc.text", destination: .hit(hit)))
        }
        for hit in privateHits {
            result.append(
                .init(
                    id: "private-" + hit.id.uuidString, title: hit.title,
                    detail: hit.locationName + "　" + hit.detail, symbol: hit.symbol, destination: .study(hit)))
        }
        var files = 0
        for path in snapshot.catalog.lessons.flatMap(\.attachments) + snapshot.loose {
            try Task.checkCancellation()
            guard path.localizedStandardContains(query) else { continue }
            result.append(
                .init(
                    id: "attachment-" + path, title: (path as NSString).lastPathComponent,
                    detail: path, symbol: "paperclip", destination: .attachment(path)))
            files += 1
            if files == 20 { break }
        }
        return result
    }
}

extension LearningSearchItem {
    var locationName: String {
        switch target {
        case .note: "个人备注"
        case .card: "私人卡片"
        case .workspace(let area): area.workspaceName
        }
    }
    var symbol: String {
        switch target {
        case .note: "note.text"
        case .card: "rectangle.stack"
        case .workspace(let area): area.symbol
        }
    }
}

extension Session {
    func openLearningHit(_ hit: LearningSearchItem) {
        switch hit.target {
        case .note: openStudySource(hit.id)
        case .card:
            privateCardTarget = hit.id
            Task { @MainActor in
                await Task.yield()
                self.panel = .review(nil)
            }
        case .workspace(let area): showStudy(area, target: hit.id)
        }
    }
}
