import StudyCore
import StudyStore
import SwiftUI

struct AcademicCourseView: View {
    let context: AcademicContext
    let course: AcademicCourse
    @State private var folded: Set<UUID> = []
    @State private var progress: AcademicCourseProgress?
    @State private var showPurchases = false
    @State private var seedOutline = false
    private var topics: [AcademicTopic] { context.record.topics.filter { $0.courseID == course.id } }

    private struct ProgressRequest: Equatable {
        let catalog: UUID?
        let revision: UUID?
        let progress: [UUID: ProgressEntry]
    }

    private var request: ProgressRequest {
        ProgressRequest(
            catalog: context.session.snapshot?.generation,
            revision: context.session.snapshot?.learningRevision, progress: context.session.personal.entries)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                progressSection
                hoursSection
                directorySection
            }
            .listStyle(.inset)
            .onChange(of: context.nav.selection, initial: true) { _, target in
                guard let target else { return }
                folded.removeAll()
                if context.record.purchases.contains(where: { $0.id == target }) { showPurchases = true }
                Task { @MainActor in
                    await Task.yield()
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
        .task(id: request) {
            let record = context.record, catalog = context.session.catalog, personal = context.session.personal
            let selected = course
            let worker = Task.detached(priority: .userInitiated) {
                AcademicCourseProgress(record: record, course: selected, catalog: catalog, personal: personal)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled { progress = result }
        }
    }

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(course.title).font(.title2.bold()).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button("编辑课程…") { context.present(.course(course)) }
                    Button("查看成绩") { context.nav.page = .grades }
                }
                if let id = course.catalogCourseID {
                    if let folder = context.session.catalog?.courses.first(where: { $0.id == id }) {
                        Label(folder.title, systemImage: "link").font(.callout).foregroundStyle(.secondary)
                    } else {
                        Label("原课程暂不可用，已保留学业记录。", systemImage: "link.badge.plus")
                            .foregroundStyle(.secondary)
                    }
                }
                if let progress {
                    meter("目录完成", progress.completed, progress.topics)
                    meter("已掌握", progress.mastered, progress.materialCount)
                    meter("已提交或评分", progress.submitted, progress.assignments)
                    if progress.learning > 0 {
                        Text("\(progress.learning) 个内容块或独立目录项仍在复习。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.vertical, 10)
        }
    }

    private func meter(_ title: String, _ value: Int, _ total: Int) -> some View {
        HStack {
            Text(title).frame(width: 100, alignment: .leading)
            ProgressView(value: Double(value), total: Double(max(1, total)))
                .accessibilityLabel(title)
            Text(total == 0 ? "暂无" : "\(value) / \(total)").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var hoursSection: some View {
        let ledger = AcademicHours(record: context.record, courseID: course.id)
        let purchases = context.record.purchases.filter { $0.courseID == course.id }.sorted { $0.date > $1.date }
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("课时").font(.headline)
                    Spacer()
                    Button("记录购买…") {
                        context.present(.purchase(.init(courseID: course.id, date: .now, units: 1)))
                    }
                    Button("安排课程…") { context.addSession(course, on: .now) }
                }
                Text(
                    "已购 \(AcademicFormat.number(ledger.purchased))　已用 \(AcademicFormat.number(ledger.consumed))　剩余 \(AcademicFormat.number(ledger.remaining))　已排 \(AcademicFormat.number(ledger.reserved))"
                )
                .monospacedDigit().textSelection(.enabled)
                if ledger.overbooked {
                    Label("已排课时超过余量，请核对购买记录或课程安排。", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if !purchases.isEmpty {
                    DisclosureGroup("购买记录", isExpanded: $showPurchases) {
                        ForEach(purchases) { purchase in
                            HStack {
                                Text(AcademicFormat.day(purchase.date))
                                Text(purchase.note).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(AcademicFormat.number(purchase.units) + " 课时")
                                Button("编辑…") { context.present(.purchase(purchase)) }
                            }
                            .padding(.vertical, 3).id(purchase.id)
                            .background(
                                context.nav.selection == purchase.id ? Color.accentColor.opacity(0.12) : Color.clear
                            )
                        }
                    }
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var directorySection: some View {
        let content = topics
        let rows = visible(content)
        return Section {
            HStack {
                Text("课程目录").font(.headline)
                Spacer()
                if content.isEmpty, course.catalogCourseID != nil {
                    Button("从关联课程生成…") { seedOutline = true }
                }
                Button("添加目录项…") { add(nil) }.accessibilityIdentifier("academics.addTopic")
            }
            .padding(.vertical, 6)
            .alert("从关联课程建立目录？", isPresented: $seedOutline) {
                Button("取消", role: .cancel) {}
                Button("建立目录") { importTopics() }
            } message: {
                Text("按当前单元和课次建立私人目录。课次会关联第一个内容块，之后可编辑或解除关联。")
            }
            if rows.isEmpty {
                Text("可按单元、章节、课次或知识点组织课程。点完成标记跟踪进度。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            ForEach(rows) { row in topicRow(row).id(row.id) }
        }
    }

    private struct OutlineRow: Identifiable {
        let topic: AcademicTopic
        let depth: Int
        let branch: Bool
        var id: UUID { topic.id }
    }

    private func visible(_ items: [AcademicTopic]) -> [OutlineRow] {
        let groups = Dictionary(grouping: items, by: \.parentID)
        var rows: [OutlineRow] = []
        func visit(_ id: UUID?, depth: Int) {
            for topic in groups[id] ?? [] {
                rows.append(.init(topic: topic, depth: depth, branch: groups[topic.id] != nil))
                if !folded.contains(topic.id) { visit(topic.id, depth: depth + 1) }
            }
        }
        visit(nil, depth: 0)
        return rows
    }

    private func topicRow(_ row: OutlineRow) -> some View {
        let item = row.topic
        let level = item.blockID.map { context.session.personal.entry($0).mastery } ?? item.mastery
        return HStack(spacing: 8) {
            if row.branch {
                Button {
                    if !folded.insert(item.id).inserted { folded.remove(item.id) }
                } label: {
                    Image(systemName: folded.contains(item.id) ? "chevron.right" : "chevron.down")
                        .font(.caption).frame(width: 14)
                }
                .buttonStyle(.plain).accessibilityLabel(folded.contains(item.id) ? "展开" : "收起")
            } else {
                Spacer().frame(width: 14)
            }
            Toggle(
                "完成 " + item.title,
                isOn: Binding(
                    get: { item.completed },
                    set: { enabled in
                        change(item) { $0.completed = enabled }
                    })
            ).toggleStyle(.checkbox).labelsHidden().fixedSize()
            Label(item.title, systemImage: item.kind.symbol).lineLimit(2).help(item.kind.label + " · " + item.title)
            Spacer(minLength: 2)
            if let id = item.blockID {
                Button {
                    context.session.openStudySource(id)
                } label: {
                    Label("回到原文", systemImage: "link").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless).help("回到原文")
            }
            Picker(
                "掌握程度",
                selection: Binding(
                    get: { level },
                    set: { next in
                        if let id = item.blockID {
                            guard context.session.catalog?.roles[id] == "block" else {
                                context.session.error = "原内容暂不可用，请检查资料或解除关联。"
                                return
                            }
                            context.session.update(id) { $0.mastery = next }
                        } else {
                            change(item) { $0.mastery = next }
                        }
                    })
            ) {
                ForEach(Mastery.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize().controlSize(.small)
            Menu {
                actions(item)
            } label: {
                Label("目录项操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.leading, CGFloat(min(8, row.depth)) * 12)
        .padding(.vertical, 5)
        .listRowBackground(context.nav.selection == item.id ? Color.accentColor.opacity(0.12) : Color.clear)
        .contextMenu { actions(item) }
    }

    @ViewBuilder private func actions(_ item: AcademicTopic) -> some View {
        Button("编辑目录项…") { context.present(.topic(item)) }
        Button("添加子项…") { add(item) }
        Button("制作复习卡片…") { context.present(.card(item.id, item.title, item.blockID)) }
    }

    private func add(_ parent: AcademicTopic?) {
        let type: AcademicTopic.Kind
        switch parent?.kind {
        case nil: type = .unit
        case .unit: type = .chapter
        case .chapter: type = .lesson
        default: type = .concept
        }
        context.present(.topic(.init(courseID: course.id, title: "", kind: type, parentID: parent?.id)))
    }

    private func importTopics() {
        guard let catalog = context.session.catalog else { return }
        let next = context.record.topicOutline(for: course, catalog: catalog)
        guard !next.isEmpty else { context.session.error = "关联课程中没有可用课次。"; return }
        context.session.updateLearning(
            "从课程生成目录",
            { records in
                guard !records.academics.topics.contains(where: { $0.courseID == course.id }) else {
                    throw context.stale
                }
                records.academics.topics.append(contentsOf: next)
            })
    }

    private func change(_ item: AcademicTopic, edit: (inout AcademicTopic) -> Void) {
        var next = item
        edit(&next)
        context.session.updateLearning(
            "更新学习进度",
            { records in
                guard let index = records.academics.topics.firstIndex(of: item) else { throw context.stale }
                records.academics.topics[index] = next
            })
    }
}
