import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicSessionEditor: View {
    let context: AcademicContext
    @State private var value: AcademicSession
    @State private var duration: String
    @State private var repeatWeeks = 1
    @State private var conflicts = 0
    @State private var checking = false

    init(context: AcademicContext, value: AcademicSession) {
        self.context = context
        _value = State(initialValue: value)
        _duration = State(initialValue: String(value.minutes))
    }

    private var existing: Bool { context.existed(value, \.sessions) }
    private var repeatable: Bool { !existing && value.status == .planned && value.makeupForID == nil }

    private struct Check: Equatable {
        let revision: UUID?
        let start: Date
        let duration: String
        let repeats: Int
        let occupied: Bool
    }

    private var request: Check {
        Check(
            revision: context.session.learningRevision, start: value.start, duration: duration,
            repeats: repeatable ? repeatWeeks : 1, occupied: value.status.occupied)
    }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "调整课程安排" : "添加课程安排",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            basics
            time
            links
        }
        .task(id: request) { await checkConflicts() }
        .onChange(of: value.courseID) { _, _ in
            value.assessmentID = nil
            value.makeupForID = nil
        }
    }

    private var basics: some View {
        let labels = context.courseLabels
        return Section("安排") {
            Picker("课程", selection: $value.courseID) {
                ForEach(context.record.courses) { Text(labels[$0.id] ?? $0.title).tag($0.id) }
            }
            TextField("名称", text: $value.title)
            Picker("类型", selection: $value.kind) {
                ForEach(AcademicSession.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("状态", selection: $value.status) {
                ForEach(AcademicSession.Status.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if value.kind != .study {
                AcademicNumber("完成后扣减课时", value: $value.units)
            }
            TextField("地点或会议说明", text: $value.location)
            if value.automatic {
                Text("保存后将保留为手动安排，重新生成计划时不会替换。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var time: some View {
        Section("上课时间") {
            DatePicker("开始时间", selection: $value.start)
            TextField("时长（分钟）", text: $duration)
            if repeatable {
                Stepper("连续 \(repeatWeeks) 周（含本周）", value: $repeatWeeks, in: 1...104)
                if repeatWeeks > 1 { Text("每周同一时间，每次安排可单独修改。").foregroundStyle(.secondary) }
            }
            if checking {
                ProgressView().controlSize(.small)
            } else if conflicts > 0 {
                Label("\(conflicts) 次安排与其他课程、自习或考试冲突。可调整时间或保留冲突。", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var links: some View {
        Section("关联") {
            AcademicTaskChoice(context: context, courseID: value.courseID, selected: $value.assessmentID)
            if value.kind == .makeup {
                let choices = context.record.sessions.filter {
                    $0.courseID == value.courseID && $0.kind == .lesson && $0.id != value.id
                        && ($0.status == .postponed || $0.status == .missed)
                }
                Picker("原课次", selection: $value.makeupForID) {
                    Text("不关联").tag(nil as UUID?)
                    ForEach(choices) { slot in
                        Text(slot.title + " · " + AcademicFormat.moment(slot.start)).tag(Optional(slot.id))
                    }
                }
            }
        }
    }

    private func series() throws -> [AcademicSession] {
        guard let minutes = Int(duration), (1...1440).contains(minutes) else {
            throw ContentError("课程安排", "请填写 1 至 1440 分钟的整数时长。")
        }
        var next = value
        next.minutes = minutes
        next.automatic = false
        if next.kind == .study { next.units = 0 }
        if next.kind != .makeup { next.makeupForID = nil }
        return try next.repeated(weeks: repeatable ? repeatWeeks : 1, calendar: .current)
    }

    private func checkConflicts() async {
        checking = true
        conflicts = 0
        guard let slots = try? series(), value.status.occupied else { checking = false; return }
        let record = context.record, id = value.id
        let worker = Task.detached(priority: .userInitiated) {
            var simulated = record
            simulated.sessions.removeAll { $0.id == id }
            simulated.sessions.append(contentsOf: slots)
            let conflicts = AcademicCalendar(record: simulated).conflicts
            return slots.filter { conflicts.contains($0.id) }.count
        }
        let count = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !Task.isCancelled { conflicts = count; checking = false }
    }

    private func remove() throws { try context.remove(value, from: \.sessions) }

    private func save() throws {
        let meetings = try series()
        let route = {
            context.nav.day = value.start
            context.nav.selection = value.id
            context.nav.page = .calendar
        }
        if meetings.count == 1, let first = meetings.first {
            try context.save(first, to: \.sessions, title: "保存课程安排", after: route)
        } else {
            try context.commit("按周安排课程", change: { $0.sessions.append(contentsOf: meetings) }, after: route)
        }
    }
}

struct AcademicAvailabilityEditor: View {
    let context: AcademicContext
    @State var value: AcademicAvailability
    private var existing: Bool { context.existed(value, \.availability) }

    var body: some View {
        AcademicForm(context: context, title: "每周可用时间", remove: existing ? { try self.remove() } : nil, save: save)
        {
            Picker("每周", selection: $value.weekday) {
                ForEach(1...7, id: \.self) { day in Text(AcademicFormat.weekday(day)).tag(day) }
            }
            clock("开始", minute: $value.startMinute, allowMidnight: false)
            clock("结束", minute: $value.endMinute, allowMidnight: true)
            Text("按这台 Mac 所在时区排程。跨午夜请拆成两天，结束时间可选 24:00。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func clock(_ label: String, minute: Binding<Int>, allowMidnight: Bool) -> some View {
        let hour = Binding(
            get: { minute.wrappedValue / 60 },
            set: { minute.wrappedValue = $0 == 24 ? 1440 : $0 * 60 + minute.wrappedValue % 60 })
        let remainder = Binding(
            get: { minute.wrappedValue % 60 },
            set: { minute.wrappedValue = minute.wrappedValue / 60 * 60 + $0 })
        return LabeledContent(label) {
            HStack {
                Picker("小时", selection: hour) {
                    ForEach(0...(allowMidnight ? 24 : 23), id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }
                Text(":")
                Picker("分钟", selection: remainder) {
                    ForEach(0...59, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }.disabled(hour.wrappedValue == 24)
            }
            .labelsHidden().fixedSize()
        }
    }

    private func remove() throws { try context.remove(value, from: \.availability) }

    private func save() throws {
        try context.save(value, to: \.availability, title: "保存可用时间") { context.nav.page = .plan }
    }
}
