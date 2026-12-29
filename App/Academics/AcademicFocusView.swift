import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicFocusView: View {
    let context: AcademicContext
    @State private var filter: UUID?
    @State private var limit = 30
    @State private var discard = false
    @State private var chosenEnd = Date.now

    private struct HistoryRequest: Equatable, Sendable {
        let revision: UUID?
        let courseID: UUID?
        let selection: UUID?
    }

    @State private var loaded: HistoryRequest?
    @State private var order: [Int] = []

    var body: some View {
        let labels = context.courseLabels
        let request = HistoryRequest(
            revision: context.session.learningRevision, courseID: filter,
            selection: context.nav.selection)
        let entries = context.record.focus
        let visible = loaded == request ? order : []
        let rows = visible.prefix(limit).compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        List {
            Section {
                if let timer = context.record.timer {
                    current(timer, course: timer.courseID.flatMap { labels[$0] })
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("专注学习").font(.title2.bold())
                            Text("选定学习目标。计时可暂停，切换工作区后仍会继续。")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("开始专注…") {
                            context.present(.timer(filter ?? context.course?.id, nil))
                        }
                        .buttonStyle(.glassProminent).accessibilityIdentifier("academics.focus.start")
                    }
                    .padding(.vertical, 12)
                }
            }
            Section {
                HStack {
                    Text("专注记录").font(.headline)
                    Spacer()
                    AcademicCourseChoice(context: context, selected: $filter).labelsHidden().frame(maxWidth: 230)
                    Button("补记时间…") { context.addStudyTime() }
                }
                if loaded != request {
                    ProgressView("读取专注记录").controlSize(.small)
                } else if rows.isEmpty {
                    Text("计时结束后会保存在这里，数学和英语训练的有效用时也会自动记录。")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { entry in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.headline).lineLimit(1)
                            let title = entry.courseID.flatMap { labels[$0] } ?? "未分配课程"
                            Text("\(title) · \(entry.origin.label) · \(AcademicFormat.moment(entry.startedAt))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(AcademicFormat.duration(entry.seconds)).monospacedDigit()
                        if let id = entry.blockID {
                            Button("原文") { context.session.openStudySource(id) }
                        }
                        Button("详情…") { context.present(.focus(entry)) }
                            .accessibilityLabel("查看专注记录 " + entry.title)
                    }
                    .padding(.vertical, 5)
                    .listRowBackground(
                        entry.id == request.selection ? Color.accentColor.opacity(0.12) : Color.clear)
                }
                if visible.count > limit { Button("显示更多记录") { limit += 50 } }
            }
        }
        .listStyle(.inset)
        .onChange(of: filter) { _, _ in limit = 30 }
        .onChange(of: context.nav.selection) { _, id in if id != nil { filter = nil } }
        .task(id: request) {
            let worker = Task.detached(priority: .userInitiated) {
                let matches = entries.indices.filter {
                    request.courseID == nil || entries[$0].courseID == request.courseID
                }
                var sorted = matches.sorted { entries[$0].startedAt > entries[$1].startedAt }
                if let target = request.selection,
                    let position = sorted.firstIndex(where: { entries[$0].id == target })
                {
                    let selected = sorted.remove(at: position)
                    sorted.insert(selected, at: 0)
                }
                return sorted
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                order = result
                loaded = request
            }
        }
    }

    private func current(_ timer: AcademicTimer, course: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let course { Text(course).foregroundStyle(.secondary) }
            Text(timer.title).font(.title2.bold()).lineLimit(2)
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    Text(AcademicFormat.clock(timer.elapsed(at: clock.date)))
                        .font(.system(.largeTitle, design: .monospaced)).fontWeight(.medium).monospacedDigit()
                        .accessibilityLabel("净专注时间 " + AcademicFormat.duration(timer.elapsed(at: clock.date)))
                }
                Spacer()
                Button(timer.runningSince == nil ? "继续" : "暂停") { toggle(timer) }
                    .accessibilityIdentifier("academics.focus.toggle")
                Button("结束并保存") { finish(timer, at: .now) }
                    .buttonStyle(.glassProminent).accessibilityIdentifier("academics.focus.finish")
                Button("放弃…", role: .destructive) { discard = true }
            }
            Text("开始于 " + AcademicFormat.moment(timer.start) + (timer.runningSince == nil ? " · 已暂停" : ""))
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("忘记结束计时？") {
                HStack {
                    DatePicker("实际结束时间", selection: $chosenEnd)
                    Button("按此时间结束") { finish(timer, at: chosenEnd) }
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.vertical, 12)
        .alert("放弃这次计时？", isPresented: $discard) {
            Button("取消", role: .cancel) {}
            Button("放弃", role: .destructive) {
                context.session.updateLearning(
                    "放弃专注计时",
                    { records in
                        guard records.academics.timer == timer else { throw context.stale }
                        records.academics.timer = nil
                    })
            }
        }
    }

    private func toggle(_ timer: AcademicTimer) {
        context.session.updateLearning(
            "暂停或继续专注",
            { records in
                guard records.academics.timer == timer else { throw context.stale }
                try records.academics.timer?.toggle(at: .now)
            })
    }

    private func finish(_ timer: AcademicTimer, at end: Date) {
        context.session.updateLearning(
            "保存专注记录",
            { records in
                guard records.academics.timer == timer else { throw context.stale }
                guard end <= .now else { throw ContentError("专注计时", "结束时间不能晚于现在。") }
                let entry = try timer.finished(at: end)
                records.academics.timer = nil
                records.academics.focus.append(entry)
            }, onSaved: { filter = nil })
    }
}

struct AcademicTimerEditor: View {
    let context: AcademicContext
    @State var courseID: UUID?
    @State var assessmentID: UUID?
    @State private var title = ""
    @State private var blockID: UUID?

    var body: some View {
        AcademicForm(context: context, title: "开始专注", confirm: "开始计时", save: start) {
            Section("学习目标") {
                TextField("本次目标", text: $title).accessibilityIdentifier("academics.focus.title")
                AcademicCourseChoice(context: context, selected: $courseID, all: "不指定")
                AcademicTaskChoice(context: context, courseID: courseID, selected: $assessmentID)
            }
            AcademicSourceChoice(context: context, selection: $blockID)
        }
        .onChange(of: courseID) { _, _ in assessmentID = nil }
        .onChange(of: assessmentID, initial: true) { _, id in
            guard let id, let work = context.record.assessments.first(where: { $0.id == id }) else { return }
            if title.isEmpty { title = work.title }
            if blockID == nil { blockID = work.blockID }
        }
    }

    private func start() throws {
        try context.commit(
            "开始专注计时",
            change: { data in
                guard data.timer == nil else { throw ContentError("专注", "另一窗口已经开始计时，请先结束。") }
                data.timer = AcademicTimer(
                    courseID: courseID, title: title, start: .now, assessmentID: assessmentID, blockID: blockID)
            }, after: { context.nav.page = .focus })
    }
}

struct AcademicFocusEditor: View {
    let context: AcademicContext
    @State var value: AcademicFocus
    private var existing: Bool { context.existed(value, \.focus) }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "专注记录" : "补记时间", remove: existing ? { try self.remove() } : nil,
            save: save
        ) {
            Section("学习任务") {
                TextField("名称", text: $value.title)
                AcademicCourseChoice(context: context, selected: $value.courseID, all: "不指定")
                AcademicTaskChoice(context: context, courseID: value.courseID, selected: $value.assessmentID)
            }
            Section(value.origin.label) {
                if value.origin == .manual {
                    DatePicker("开始", selection: $value.startedAt)
                    DatePicker("结束", selection: $value.endedAt)
                } else {
                    LabeledContent("开始", value: AcademicFormat.moment(value.startedAt))
                    LabeledContent("结束", value: AcademicFormat.moment(value.endedAt))
                    LabeledContent("净专注", value: AcademicFormat.duration(value.seconds))
                    LabeledContent("专注区间", value: "\(value.intervals.count) 段")
                }
            }
            AcademicSourceChoice(context: context, selection: $value.blockID)
        }
        .onChange(of: value.courseID) { _, _ in value.assessmentID = nil }
    }

    private func remove() throws { try context.remove(value, from: \.focus) }

    private func save() throws {
        var next = value
        if next.origin == .manual {
            guard next.startedAt < next.endedAt, next.endedAt <= .now else {
                throw ContentError("补记时间", "结束时间应晚于开始时间，且不晚于现在。")
            }
            next.intervals = [.init(next.startedAt, next.endedAt)]
        }
        try context.save(next, to: \.focus, title: "保存专注记录") { context.nav.page = .focus }
    }
}
