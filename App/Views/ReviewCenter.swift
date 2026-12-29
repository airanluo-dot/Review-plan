import AppKit
import StudyCore
import StudyMath
import StudyStore
import SwiftUI

struct ReviewCenter: View {
    let session: Session
    private enum Page: String, CaseIterable {
        case today = "今日复习", overdue = "逾期", vocabulary = "英语词汇", cards = "私人卡片", history = "完整历史"
    }

    @State private var page: Page
    @State private var historyOf: UUID?
    @State private var course: UUID?
    @State private var unit: UUID?
    @State private var todayOnly = false
    @State private var historyLimit = 40
    @State private var studying: UUID?
    @State private var recorded: VaultReviewEvent?
    @State private var result: ReviewStudy?
    @State private var failure: String?
    @State private var privateWordCount = 0
    @State private var privateCardCount = 0
    @State private var refresh = UUID()

    init(session: Session, historyOf: UUID?) {
        self.session = session
        _historyOf = State(initialValue: historyOf)
        _page = State(
            initialValue: session.privateCardTarget != nil ? .cards : (historyOf == nil ? .today : .history))
    }

    private struct Request: Equatable {
        let generation: UUID?
        let events: Int
        let learning: UUID?
        let entries: [UUID: ProgressEntry]
        let course: UUID?
        let unit: UUID?
        let todayOnly: Bool
        let history: Bool
        let historyOf: UUID?
        let refresh: UUID
    }

    private var request: Request {
        Request(
            generation: session.snapshot?.generation, events: session.personal.reviewEvents.count,
            learning: session.learningRevision, entries: session.personal.entries, course: course, unit: unit,
            todayOnly: todayOnly,
            history: page == .history, historyOf: historyOf, refresh: refresh)
    }

    var body: some View {
        let input = request
        VStack(spacing: 0) {
            HStack {
                if studying != nil {
                    Button("返回", systemImage: "chevron.left") { studying = nil }
                        .keyboardShortcut(.cancelAction)
                }
                Label("复习中心", systemImage: "calendar.badge.checkmark").font(.headline)
                Spacer()
                if studying == nil {
                    Button("完成") { session.panel = nil }
                        .keyboardShortcut(.cancelAction).accessibilityIdentifier("reviewCenter.done")
                }
            }
            .padding(.horizontal, 20).frame(height: 48)
            Divider()
            if let failure {
                ContentUnavailableView {
                    Label("无法整理复习记录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") { refresh = UUID() }
                }
            } else if let studying, let item = result?.subjects[studying] {
                ReviewCard(session: session, item: item) { event in
                    recorded = event
                    self.studying = nil
                }.id(item.id)
            } else if studying != nil, result != nil {
                ContentUnavailableView("找不到原内容块", systemImage: "doc.questionmark")
            } else {
                if studying == nil { filters }
                if let result {
                    if let recorded {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("已记录「\(recorded.result.feedback)」").font(.callout.bold())
                            ReviewStorageLabel(session: session, event: recorded)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                    }
                    content(result)
                } else {
                    ProgressView("正在整理复习记录…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 530, idealWidth: 690, maxWidth: 990, minHeight: 390, idealHeight: 535, maxHeight: 900)
        .disabled(session.busy != nil)
        .interactiveDismissDisabled(session.busy != nil)
        .task(id: input) { await load(input) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in refresh = UUID() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            refresh = UUID()
        }
        .onChange(of: session.snapshot?.generation) { _, _ in
            if let course, session.catalog?.roles[course] != "folder-1" { self.course = nil }
            if let unit, session.catalog?.roles[unit] != "folder-2" { self.unit = nil }
        }
    }

    private var filters: some View {
        VStack(spacing: 12) {
            Picker("复习范围", selection: $page) {
                ForEach(Page.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(value).accessibilityIdentifier("reviewCenter.page." + value.rawValue)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: page) { _, new in
                if new != .history { historyOf = nil }
                recorded = nil
            }
            if page == .cards {
                Text("本机保存了 \(session.learning.cards.count) 张私人卡片。")
                    .font(.callout).foregroundStyle(.secondary)
            } else if historyOf != nil {
                HStack {
                    Text("只显示当前内容块的记录").accessibilityIdentifier("reviewCenter.filteredHistory")
                    Spacer()
                    Button("显示全部历史") { historyOf = nil }.buttonStyle(.link)
                }
            } else if let catalog = session.catalog {
                let selected = catalog.courses.first { $0.id == course }
                let units = selected.map { catalog.units(in: $0) } ?? catalog.units
                HStack {
                    Picker("课程", selection: $course) {
                        Text("全部课程").tag(UUID?.none)
                        ForEach(catalog.courses) { Text($0.title).tag(Optional($0.id)) }
                    }
                    .onChange(of: course) { _, _ in unit = nil }
                    Picker("单元", selection: $unit) {
                        Text("全部单元").tag(UUID?.none)
                        ForEach(units) {
                            Text(selected == nil ? $0.path : $0.title).tag(Optional($0.id))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    @ViewBuilder private func content(_ study: ReviewStudy) -> some View {
        switch page {
        case .today:
            if course == nil && unit == nil && (privateCardCount > 0 || privateWordCount > 0) {
                HStack(spacing: 16) {
                    if privateCardCount > 0 {
                        Button("私人卡片 · 待复习 \(privateCardCount)") { page = .cards }
                    }
                    if privateWordCount > 0 {
                        Button("个人词库 · 待复习 \(privateWordCount)", action: openEnglish)
                    }
                }
                .padding(.bottom, 8)
            }
            if !study.today.isEmpty {
                Text("今日到期 \(study.today.count - study.overdue.count) 项，逾期 \(study.overdue.count) 项")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            items(study.today, empty: "今天没有到期课程内容", hint: "记录首次复习后，这里会按建议时间列出今日到期和逾期内容。")
        case .overdue:
            items(study.overdue, empty: "没有逾期内容", hint: "建议日期在今天之前的内容会出现在这里。")
        case .vocabulary:
            HStack {
                Text("课程词条 · 反馈次数仅含正文复习").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("个人词库与训练…", action: openEnglish)
                    .accessibilityIdentifier("reviewCenter.openEnglish")
            }.padding(.horizontal, 20).padding(.bottom, 8)
            if !study.words.isEmpty { statistics(study.statistics) }
            items(study.words, empty: "没有英语词条", hint: "在课程中添加词汇模块，每个词条独立写在一个内容块里。")
        case .cards:
            PrivateReviewList(session: session)
        case .history:
            history(study)
        }
    }

    private func statistics(_ stats: ReviewStudy.Statistics) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("共 \(stats.total) 个词条 · 今日到期 \(stats.dueToday) · 当前手动掌握 \(stats.mastered)")
                    .font(.headline)
                Spacer()
                Picker("统计时段", selection: $todayOnly) {
                    Text("全部时间").tag(false)
                    Text("今天").tag(true)
                }
                .labelsHidden().fixedSize()
            }
            if stats.events == 0 {
                Text("所选时段还没有复习记录。").foregroundStyle(.secondary)
            } else {
                Text("复习了 \(stats.reviewed) 个不同词条，共 \(stats.events) 次").monospacedDigit()
                    .accessibilityIdentifier("reviewCenter.count")
                HStack {
                    ForEach(VaultReviewEvent.Result.allCases, id: \.self) { result in
                        Text("\(result.feedback) \(stats.feedback[result, default: 0]) 次")
                    }
                }
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
    }

    @ViewBuilder private func items(_ list: [ReviewStudy.Item], empty: String, hint: String) -> some View {
        if list.isEmpty {
            ContentUnavailableView(empty, systemImage: "calendar", description: Text(hint))
        } else {
            List(list) { item in
                HStack(spacing: 12) {
                    subject(item)
                    Spacer()
                    if let date = item.due {
                        Text(date, format: .dateTime.month().day().hour().minute())
                            .foregroundStyle(.secondary).font(.callout).monospacedDigit()
                            .accessibilityLabel("建议复习时间 " + date.formatted())
                    }
                    Button(item.vocabulary ? "回忆" : "复习") {
                        studying = item.id; recorded = nil
                    }
                    .accessibilityLabel((item.vocabulary ? "回忆 " : "复习 ") + item.title)
                    .accessibilityIdentifier("reviewCenter.practice." + item.id.uuidString)
                    jump(item)
                }.buttonStyle(.bordered).padding(.vertical, 5)
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder private func history(_ study: ReviewStudy) -> some View {
        if study.history.isEmpty {
            ContentUnavailableView("没有复习记录", systemImage: "clock")
        } else {
            List {
                ForEach(study.history.prefix(historyLimit)) { event in
                    let item = study.subjects[event.subjectID]
                    HStack(spacing: 12) {
                        if let item { subject(item) } else { Text("原内容暂不可用").foregroundStyle(.secondary) }
                        Spacer()
                        Text(event.result.feedback).fontWeight(.medium)
                        Text(event.date.formatted(date: .abbreviated, time: .standard))
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        if let item { jump(item) }
                    }.buttonStyle(.bordered).padding(.vertical, 5)
                }
                if historyLimit < study.history.count {
                    Button("显示更多记录（还剩 \(study.history.count - historyLimit) 条）") { historyLimit += 40 }
                        .accessibilityIdentifier("reviewCenter.more")
                }
            }
            .listStyle(.inset)
        }
    }

    private func subject(_ item: ReviewStudy.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).lineLimit(1)
            Text(item.context).lineLimit(1).font(.caption).foregroundStyle(.secondary).help(item.context)
        }.accessibilityElement(children: .combine)
    }

    private func jump(_ item: ReviewStudy.Item) -> some View {
        Button("回到正文") {
            session.panel = nil
            session.openStudySource(item.id)
        }
        .accessibilityLabel("回到正文 " + item.title)
        .accessibilityIdentifier("reviewCenter.jump." + item.id.uuidString)
    }

    private func openEnglish() {
        session.panel = nil
        session.showStudy(.english)
    }

    private func load(_ input: Request) async {
        guard let catalog = session.catalog else { return }
        let personal = session.personal, now = Date(), calendar = Calendar.current
        let learning = session.learning
        failure = nil
        if page != .cards { result = nil }
        historyLimit = 40
        let worker = Task.detached(priority: .userInitiated) {
            let study = try ReviewStudy(
                catalog: catalog, personal: personal, now: now, calendar: calendar,
                course: input.course, unit: input.unit, todayOnly: input.todayOnly,
                includeHistory: input.history, historyOf: input.historyOf, english: learning.english)
            let dayEnd = calendar.dateInterval(of: .day, for: now)?.end ?? now
            let words = try learning.english.memory(personal: personal)
            let cards = try learning.cardMemory()
            let wordCount = learning.english.words.lazy.filter {
                !$0.archived && ($0.reviewBlockID.flatMap { catalog.roles[$0] } != "block")
                    && (words[$0.id]?.due ?? .distantFuture) < dayEnd
            }.count
            let cardCount = learning.cards.lazy.filter {
                !$0.suspended && (cards[$0.id]?.due ?? $0.created) < dayEnd
            }.count
            return (study, wordCount, cardCount)
        }
        let loaded = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, request == input else { return }
        switch loaded {
        case .success(let summary):
            result = summary.0
            privateWordCount = summary.1
            privateCardCount = summary.2
        case .failure(let error): failure = error.localizedDescription
        }
    }
}

private struct ReviewCard: View {
    let session: Session
    let item: ReviewStudy.Item
    let saved: (VaultReviewEvent) -> Void
    @State private var revealed = false

    var body: some View {
        VStack(spacing: 16) {
            Text(item.context).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            ScrollView {
                if item.vocabulary && !revealed {
                    VStack(spacing: 12) {
                        Text(item.title).font(.largeTitle.bold()).textSelection(.enabled)
                        Text("先回忆词义和例句，再揭示原文。").foregroundStyle(.secondary)
                    }.padding(.vertical, 50)
                } else {
                    MathText(item.block.text, size: session.zoom)
                }
            }
            if item.vocabulary && !revealed {
                Button("揭示释义和例句") { revealed = true }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("reviewCenter.reveal")
            } else {
                Text("这次复习怎么样？").font(.headline)
                ReviewFeedback(session: session, block: item.id, saved: saved)
            }
            ReviewStorageLabel(session: session, event: nil)
        }
        .padding(24)
    }
}
