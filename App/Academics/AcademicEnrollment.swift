import Foundation
import StudyCore
import StudyStore
import SwiftUI

private struct AcademicMaterialPicker: View {
    let context: AcademicContext
    @Binding var selected: UUID?
    @Binding var title: String

    var body: some View {
        let courses = context.session.catalog?.courses.filter { $0.id != Catalog.inboxID } ?? []
        Picker("关联资料库课程", selection: $selected) {
            Text("暂不关联").tag(nil as UUID?)
            if let id = selected, !courses.contains(where: { $0.id == id }) {
                Text("原课程暂不可用").tag(Optional(id))
            }
            ForEach(courses) { folder in Text(folder.title).tag(Optional(folder.id)) }
        }
        .onChange(of: selected) { old, new in
            let prior = courses.first { $0.id == old }?.title
            if let next = courses.first(where: { $0.id == new }), title.isEmpty || title == prior {
                title = next.title
            }
        }
    }
}

struct AcademicSetup: View {
    let context: AcademicContext
    @State private var school = ""
    @State private var term = ""
    @State private var start = Date.now
    @State private var end = Calendar.current.date(byAdding: .month, value: 4, to: .now) ?? .now
    @State private var course = ""
    @State private var linked: UUID?

    var body: some View {
        AcademicForm(context: context, title: "建立第一门课程", confirm: "建立课程", save: create) {
            Section("学校与学期") {
                TextField("学校", text: $school).accessibilityIdentifier("academics.setup.school")
                TextField("学期", text: $term).accessibilityIdentifier("academics.setup.term")
                DatePicker("开学", selection: $start, displayedComponents: .date)
                DatePicker("结束日（含）", selection: $end, displayedComponents: .date)
            }
            Section("课程") {
                AcademicMaterialPicker(context: context, selected: $linked, title: $course)
                TextField("课程名称", text: $course).accessibilityIdentifier("academics.setup.course")
                Text("初始使用 4 分制和项目权重。可从学校菜单编辑评分规则，在课程菜单调整学分与目标。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            if let source = context.session.lesson?.course, source.id != Catalog.inboxID {
                linked = source.id
            }
        }
    }

    private func create() throws {
        let school = AcademicSchool(title: self.school)
        let term = try AcademicTerm(
            schoolID: school.id, title: self.term, start: Calendar.current.startOfDay(for: start),
            end: exclusiveEnd(end))
        let course = AcademicCourse(termID: term.id, title: self.course, catalogCourseID: linked)
        try context.commit(
            "建立学校、学期与课程",
            change: { record in
                record.schools.append(school)
                record.terms.append(term)
                record.courses.append(course)
            },
            after: {
                context.choose(course); context.nav.page = .course
            })
    }
}

private func exclusiveEnd(_ day: Date) throws -> Date {
    guard let end = Calendar.current.dateInterval(of: .day, for: day)?.end else {
        throw ContentError("学期", "无法确定结束日。")
    }
    return end
}

struct AcademicSchoolEditor: View {
    let context: AcademicContext
    @State var value: AcademicSchool
    private var existing: Bool { context.existed(value, \.schools) }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "学校与评分规则" : "新建学校",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            Section("学校") {
                TextField("名称", text: $value.title)
                Picker("默认计分方式", selection: $value.weighting) {
                    ForEach(AcademicWeighting.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text(value.weighting.hint).font(.callout).foregroundStyle(.secondary)
                Toggle("缺考按零分计入", isOn: $value.absenceCountsAsZero)
                Text("关闭后缺考不参与计算。免除项目始终不计分，未提交和待评分项目保留未定权重。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("等级与绩点") {
                HStack {
                    Text("最低百分比").frame(width: 100)
                    Text("等级").frame(maxWidth: .infinity)
                    Text("绩点").frame(width: 75)
                    Spacer().frame(width: 20)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(value.bands.indices, id: \.self) { index in
                    HStack {
                        AcademicNumber("最低百分比", value: $value.bands[index].threshold, compact: true)
                            .frame(width: 100)
                        TextField("等级", text: $value.bands[index].mark).labelsHidden().textFieldStyle(
                            .roundedBorder)
                        AcademicNumber("绩点", value: $value.bands[index].points, compact: true)
                            .frame(width: 75)
                        Button {
                            value.bands.remove(at: index)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).frame(width: 20).accessibilityLabel("移除此等级")
                    }
                }
                HStack {
                    Button("增加等级") { value.bands.append(.init(0, "", 0)) }
                    Spacer()
                    Button("恢复 4 分制") { value.bands = AcademicBand.fourPoint }
                }
                Text("使用不高于得分的最高分数线，必须包含 0 分。修改会重算该校全部学期。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func remove() throws { try context.remove(value, from: \.schools) }

    private func save() throws {
        let creating = !existing
        try context.save(value, to: \.schools, title: "保存学校评分规则") {
            if creating { context.choose(value); context.nav.page = .course }
        }
    }
}

struct AcademicTermEditor: View {
    let context: AcademicContext
    @State private var value: AcademicTerm
    @State private var lastDay: Date
    private var existing: Bool { context.existed(value, \.terms) }

    init(context: AcademicContext, initial: AcademicTerm) {
        self.context = context
        _value = State(initialValue: initial)
        _lastDay = State(initialValue: initial.end.addingTimeInterval(-1))
    }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "编辑学期" : "新建学期",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            Picker("学校", selection: $value.schoolID) {
                ForEach(context.record.schools) { Text($0.title).tag($0.id) }
            }
            TextField("学期名称", text: $value.title)
            DatePicker("开学", selection: $value.start, displayedComponents: .date)
            DatePicker("结束日（含）", selection: $lastDay, displayedComponents: .date)
        }
    }

    private func remove() throws { try context.remove(value, from: \.terms) }

    private func save() throws {
        var next = value
        let original = context.nav.sheet?.baseline.terms.first { $0.id == value.id }
        if original?.start != value.start { next.start = Calendar.current.startOfDay(for: value.start) }
        if original?.end.addingTimeInterval(-1) != lastDay { next.end = try exclusiveEnd(lastDay) }
        try context.save(next, to: \.terms, title: "保存学期") {
            context.choose(next)
            context.nav.page = .course
        }
    }
}

struct AcademicCourseEditor: View {
    let context: AcademicContext
    @State private var value: AcademicCourse
    @State private var usePublished: Bool
    @State private var reportedScore: String
    @State private var reportedMark: String?

    init(context: AcademicContext, value: AcademicCourse) {
        self.context = context
        _value = State(initialValue: value)
        _usePublished = State(initialValue: value.officialGrade != nil)
        _reportedScore = State(initialValue: value.officialGrade?.percent.map(AcademicNumber.display) ?? "")
        _reportedMark = State(initialValue: value.officialGrade?.mark)
    }

    private var existing: Bool { context.existed(value, \.courses) }
    private var rule: AcademicWeighting {
        value.weighting ?? context.record.school(for: value)?.weighting ?? .relative
    }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "编辑课程与目标" : "新建课程",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            Section("课程") {
                Picker("学期", selection: $value.termID) {
                    ForEach(context.record.terms) { term in
                        let school = context.record.schools.first { $0.id == term.schoolID }
                        Text((school?.title ?? "") + " › " + term.title).tag(term.id)
                    }
                }
                AcademicMaterialPicker(context: context, selected: $value.catalogCourseID, title: $value.title)
                TextField("课程名称", text: $value.title)
                AcademicNumber("学分", value: $value.credits)
                AcademicNumber("目标总评（%）", value: $value.targetPercent)
            }
            official
            Section("成绩计算") {
                Picker("计分方式", selection: $value.weighting) {
                    Text("跟随学校").tag(nil as AcademicWeighting?)
                    ForEach(AcademicWeighting.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                Text(rule.hint).font(.callout).foregroundStyle(.secondary)
                if rule == .categories {
                    ForEach(AcademicAssessment.Kind.allCases, id: \.self) { kind in
                        AcademicNumber(
                            kind.label + "权重",
                            value: Binding(
                                get: { value.categoryWeights[kind] },
                                set: { value.categoryWeights[kind] = $0 }))
                    }
                    Text("权重按比例归一化。尚未登记项目的非零类别会保留为未定成绩。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var official: some View {
        let school = context.record.school(for: value)
        return Section("学校成绩单") {
            Toggle("采用学校公布的总评", isOn: $usePublished)
                .accessibilityIdentifier("academics.officialGrade")
            if usePublished {
                TextField("学校总评（%）", text: $reportedScore, prompt: Text("只有等级时留空"))
                Picker("学校等级", selection: $reportedMark) {
                    Text("按总评分数换算").tag(nil as String?)
                    ForEach(school?.bands ?? [], id: \.mark) { band in
                        Text(band.mark + " · " + AcademicFormat.number(band.points) + " 绩点").tag(
                            Optional(band.mark))
                    }
                }
                Text("填入等级后按等级计算 GPA。保留原有评分项目，自动计划会跳过这门课程。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func remove() throws { try context.remove(value, from: \.courses) }

    private func save() throws {
        var next = value
        if usePublished {
            var score: Double?
            if !reportedScore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let number = AcademicNumber.parse(reportedScore) else {
                    throw ContentError("学校成绩单", "请填写有效的百分制成绩。")
                }
                score = number
            }
            next.officialGrade = AcademicOfficialGrade(percent: score, mark: reportedMark)
        } else {
            next.officialGrade = nil
        }
        try context.save(next, to: \.courses, title: "保存课程") {
            context.choose(next)
            if context.nav.page != .grades { context.nav.page = .course }
        }
    }
}

struct AcademicTopicEditor: View {
    let context: AcademicContext
    @State var value: AcademicTopic
    private var existing: Bool { context.existed(value, \.topics) }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "编辑目录项" : "添加目录项",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            Section("课程目录") {
                TextField("名称", text: $value.title)
                Picker("层级", selection: $value.kind) {
                    ForEach(AcademicTopic.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("上级目录", selection: $value.parentID) {
                    Text("课程下一级").tag(nil as UUID?)
                    ForEach(context.record.topics.filter { $0.id != value.id && $0.courseID == value.courseID }) {
                        Text($0.kind.label + " · " + $0.title).tag(Optional($0.id))
                    }
                }
                Toggle("已完成", isOn: $value.completed)
                if value.blockID == nil {
                    Picker("掌握程度", selection: $value.mastery) {
                        ForEach(Mastery.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } else {
                    Text("掌握程度与关联内容块共享。").foregroundStyle(.secondary)
                }
            }
            AcademicSourceChoice(context: context, selection: $value.blockID)
        }
    }

    private func remove() throws { try context.remove(value, from: \.topics) }
    private func save() throws {
        try context.save(value, to: \.topics, title: "保存课程目录") {
            context.nav.page = .course
            context.nav.selection = value.id
        }
    }
}

struct AcademicPurchaseEditor: View {
    let context: AcademicContext
    @State var value: AcademicPurchase
    private var existing: Bool { context.existed(value, \.purchases) }

    var body: some View {
        AcademicForm(
            context: context, title: existing ? "编辑购买记录" : "记录购买课时",
            remove: existing ? { try self.remove() } : nil, save: save
        ) {
            DatePicker("购买日期", selection: $value.date, displayedComponents: .date)
            AcademicNumber("购买课时", value: $value.units)
            TextField("备注", text: $value.note)
        }
    }

    private func remove() throws { try context.remove(value, from: \.purchases) }
    private func save() throws { try context.save(value, to: \.purchases, title: "保存课时购买记录") }
}
