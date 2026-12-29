import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicPlanView: View {
    let context: AcademicContext
    @State private var days = 14
    @State private var block = 30
    @State private var pause = 5
    @State private var limit = 20

    var body: some View {
        let record = context.record
        let windows = record.availability.sorted {
            $0.weekday == $1.weekday ? $0.startMinute < $1.startMinute : $0.weekday < $1.weekday
        }
        let finished = Set(record.courses.filter { $0.officialGrade != nil }.map(\.id))
        let goals = record.assessments.filter {
            $0.status == .notSubmitted && $0.estimatedMinutes > 0 && !finished.contains($0.courseID)
        }
        let automatic = record.sessions.filter { $0.automatic && $0.status == .planned && $0.end > .now }
            .sorted { $0.start < $1.start }
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("自动学习计划").font(.title2.bold())
                        Spacer()
                        Button(automatic.isEmpty ? "预览计划…" : "重新安排…") { generate() }
                            .buttonStyle(.glassProminent)
                            .disabled(windows.isEmpty || (goals.isEmpty && automatic.isEmpty))
                            .accessibilityIdentifier("academics.generate")
                    }
                    Text("按各课程的截止时间、近期成绩和近 30 天的复习反馈分配时间。会避开上课、考试和手动安排。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Stepper("从今天起 \(days) 天", value: $days, in: 1...90)
                    Stepper("每段最多 \(block) 分钟", value: $block, in: 5...180, step: 5)
                    Stepper("间隔休息 \(pause) 分钟", value: $pause, in: 0...60, step: 5)
                }
                .padding(.vertical, 10)
            }
            Section {
                HStack {
                    Text("每周可用时间").font(.headline)
                    Spacer()
                    Button("添加时段…") { context.addAvailability() }
                        .accessibilityIdentifier("academics.addAvailability")
                }
                if windows.isEmpty {
                    Text("添加至少一个时段，例如周一晚 18:00 至 19:00。").foregroundStyle(.secondary)
                }
                ForEach(windows) { window in
                    HStack {
                        Text(AcademicFormat.weekday(window.weekday)).frame(width: 50, alignment: .leading)
                        Text(
                            AcademicFormat.time(window.startMinute) + " – " + AcademicFormat.time(window.endMinute)
                        )
                        .monospacedDigit()
                        Spacer()
                        Button("编辑…") { context.present(.available(window)) }
                            .accessibilityLabel("编辑 " + AcademicFormat.weekday(window.weekday) + "的可用时间")
                    }
                    .padding(.vertical, 4)
                }
            }
            Section {
                HStack {
                    Text("待安排项目（\(goals.count)）").font(.headline)
                    Spacer()
                    if let course = context.course {
                        Button("添加评分项目…") { context.addAssessment(course) }
                    } else {
                        Button("添加课程…") { context.addCourse() }
                    }
                }
                if goals.isEmpty {
                    Text("未结课课程中，未提交且预计用时大于 0 的项目会出现在这里。").foregroundStyle(.secondary)
                } else {
                    ForEach(goals.prefix(limit)) { item in
                        HStack {
                            Text(item.title).lineLimit(1)
                            Spacer()
                            if let due = item.due { Text(AcademicFormat.moment(due)).foregroundStyle(.secondary) }
                            Text("\(item.estimatedMinutes) 分钟")
                            Button("调整…") { context.present(.assessment(item)) }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            if !automatic.isEmpty {
                Section("已安排的自动计划") {
                    ForEach(automatic.prefix(limit)) { slot in
                        HStack {
                            Text(slot.title).lineLimit(1)
                            Spacer()
                            Text(AcademicFormat.moment(slot.start)).foregroundStyle(.secondary)
                            Text("\(slot.minutes) 分钟")
                            Button("调整…") { context.present(.session(slot)) }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            if max(goals.count, automatic.count) > limit { Button("显示更多") { limit += 40 } }
        }
        .listStyle(.inset)
    }

    private func generate() {
        let session = context.session
        let record = context.record, catalog = session.catalog, personal = session.personal
        let horizon = days, minutes = block, rest = pause
        session.perform("生成学习计划") {
            let worker = Task.detached(priority: .userInitiated) {
                try AcademicPlan(
                    record: record, now: .now, days: horizon, blockMinutes: minutes,
                    breakMinutes: rest, calendar: .current, catalog: catalog, personal: personal)
            }
            let plan = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            context.present(.preview(plan))
        }
    }
}

struct AcademicPlanPreview: View {
    let context: AcademicContext
    let plan: AcademicPlan
    @State private var limit = 20

    var body: some View {
        let missing = plan.allocations.reduce(0) { $0 + $1.unscheduled }
        let labels = context.courseLabels
        AcademicForm(
            context: context, title: "核对学习计划",
            confirm: plan.proposed.isEmpty && !plan.replacements.isEmpty ? "移除旧安排" : "应用计划", save: apply
        ) {
            Section("计划变更") {
                Text("新增 \(plan.proposed.count) 次自习，替换 \(plan.replacements.count) 次计划期内尚未开始的自动安排。")
                    .fixedSize(horizontal: false, vertical: true)
                if missing > 0 {
                    Label("有 \(missing) 分钟尚未排入，请检查可用时段和截止时间。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("已完成的自习、关联的专注时间和保留的手动自习会抵扣预计用时，重叠区间只计算一次。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("时间分配（分钟）") {
                ForEach(plan.allocations.prefix(limit)) { request in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(request.assessment.title).font(.headline)
                        Text(
                            "预计 \(request.assessment.estimatedMinutes) · 巩固 +\(request.additional) · 抵扣 \(request.credited) · 已排 \(request.scheduled)"
                        )
                        .foregroundStyle(.secondary).font(.callout)
                        if request.unscheduled > 0 {
                            let hint = request.outsideTerm ? "本期无适用学期时段，未排 " : "待安排 "
                            Text((request.overdue ? "已逾期，未排 " : hint) + "\(request.unscheduled) 分钟")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            if !plan.proposed.isEmpty {
                Section("新安排") {
                    ForEach(plan.proposed.prefix(limit)) { slot in
                        VStack(alignment: .leading, spacing: 4) {
                            Text((labels[slot.courseID] ?? "课程") + " · " + slot.title)
                            Text(AcademicFormat.moment(slot.start) + " · \(slot.minutes) 分钟")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if max(plan.allocations.count, plan.proposed.count) > limit {
                Button("显示更多") { limit += 40 }
            }
        }
    }

    private func apply() throws {
        guard !plan.proposed.isEmpty || !plan.replacements.isEmpty else {
            throw ContentError("学习计划", "没有可应用的安排。请先补充可用时间或调整截止日期。")
        }
        if let first = plan.proposed.first, first.end <= .now {
            throw ContentError("学习计划", "预览中的首个时段已过去，请重新生成。")
        }
        try context.commit(
            "应用学习计划", change: { try plan.apply(to: &$0) },
            after: {
                context.nav.day = plan.proposed.first?.start ?? .now
                context.nav.selection = plan.proposed.first?.id
                context.nav.page = .calendar
            })
    }
}
