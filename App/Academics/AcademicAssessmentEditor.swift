import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicAssessmentEditor: View {
    let context: AcademicContext
    @State private var value: AcademicAssessment
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var score: String
    @State private var prediction: String
    @State private var estimate: String
    @State private var length: String

    init(context: AcademicContext, initial: AcademicAssessment) {
        self.context = context
        _value = State(initialValue: initial)
        let newExam = initial.kind == .exam && !context.existed(initial, \.assessments)
        _hasDue = State(initialValue: initial.due != nil || newExam)
        _due = State(initialValue: initial.due ?? Calendar.current.date(byAdding: .day, value: 7, to: .now) ?? .now)
        _score = State(initialValue: initial.score.map(AcademicNumber.display) ?? "")
        _prediction = State(initialValue: initial.predictedScore.map(AcademicNumber.display) ?? "")
        _estimate = State(initialValue: String(initial.estimatedMinutes))
        _length = State(initialValue: String(initial.examMinutes))
    }

    private var existing: Bool { context.existed(value, \.assessments) }
    private var course: AcademicCourse? { context.record.courses.first { $0.id == value.courseID } }
    private var rule: AcademicWeighting? {
        guard let course else { return nil }
        return course.weighting ?? context.record.school(for: course)?.weighting
    }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "编辑评分项目" : "新增评分项目",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            basic
            grading
            timing
            Section("要求与备注") { TextEditor(text: $value.note).frame(minHeight: 65) }
            AcademicSourceChoice(context: context, selection: $value.blockID)
        }
    }

    private var basic: some View {
        let labels = context.courseLabels
        return Section("项目") {
            Picker("课程", selection: $value.courseID) {
                ForEach(context.record.courses) { Text(labels[$0.id] ?? $0.title).tag($0.id) }
            }
            TextField("名称", text: $value.title).accessibilityIdentifier("academics.assessment.name")
            Picker("类型", selection: $value.kind) {
                ForEach(AcademicAssessment.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        }
    }

    private var grading: some View {
        Section("成绩") {
            Picker("状态", selection: $value.status) {
                ForEach(AcademicAssessment.Status.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("academics.assessment.status")
            AcademicNumber("满分", value: $value.possible)
            if value.status == .graded {
                TextField("实得分", text: $score, prompt: Text("零分请填写 0"))
                    .accessibilityIdentifier("academics.assessment.score")
            } else if value.status.pending {
                TextField("预估得分", text: $prediction, prompt: Text("可选，仅用于模拟"))
            }
            if rule == .relative { AcademicNumber("相对权重", value: $value.weight) }
            if rule == .categories, let course {
                LabeledContent("类别权重", value: AcademicFormat.number(course.categoryWeights[value.kind]))
            }
            if let rule { Text(rule.hint).font(.callout).foregroundStyle(.secondary) }
            if value.score != nil, value.status != .graded {
                Label("保存后将移除原来的实得分。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
    }

    private var timing: some View {
        Section("时间与计划") {
            Toggle(value.kind == .exam ? "设置考试时间" : "设置截止时间", isOn: $hasDue)
            if hasDue {
                DatePicker(value.kind == .exam ? "开考" : "截止", selection: $due)
                if value.kind == .exam { TextField("考试时长（分钟）", text: $length) }
            }
            TextField("预计准备时间（分钟）", text: $estimate)
            Text("仅未提交项目参与自动排程。预计时间填 0 可跳过此项。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func remove() throws { try context.remove(value, from: \.assessments) }

    private func save() throws {
        var next = value
        next.due = hasDue ? due : nil
        next.score = nil
        next.predictedScore = nil
        if value.status == .graded {
            guard let actual = AcademicNumber.parse(score) else {
                throw ContentError("实得分", "请选择待评分或明确填写分数，实际为零分时请填写 0。")
            }
            next.score = actual
        } else if value.status.pending && !prediction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let estimate = AcademicNumber.parse(prediction) else {
                throw ContentError("预估得分", "请填写数字或留空。")
            }
            next.predictedScore = estimate
        }
        guard let minutes = Int(estimate) else { throw ContentError("预计准备时间", "请填写整数分钟。") }
        next.estimatedMinutes = minutes
        if hasDue && value.kind == .exam {
            guard let minutes = Int(length) else { throw ContentError("考试时长", "请填写整数分钟。") }
            next.examMinutes = minutes
        }
        try context.save(next, to: \.assessments, title: "保存评分项目") {
            if let course { context.choose(course) }
            if context.nav.page == .calendar, let date = next.due {
                context.nav.day = date
            } else {
                context.nav.page = .grades
            }
            context.nav.selection = next.id
        }
    }
}
