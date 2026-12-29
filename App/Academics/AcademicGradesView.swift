import Foundation
import StudyCore
import StudyStore
import SwiftUI

struct AcademicGradeView: View {
    let context: AcademicContext
    let course: AcademicCourse
    let term: AcademicTerm
    let school: AcademicSchool
    @State private var transcript = false
    @State private var filter: AcademicAssessment.Status?

    private var items: [AcademicAssessment] {
        context.record.assessments.filter { $0.courseID == course.id }.sorted {
            let left = $0.due ?? .distantFuture, right = $1.due ?? .distantFuture
            return left == right ? $0.id.uuidString < $1.id.uuidString : left < right
        }
    }

    var body: some View {
        let list = items
        let grade = AcademicGrade(course: course, school: school, assessments: list)
        ScrollViewReader { proxy in
            List {
                summary(grade)
                if course.officialGrade == nil { AcademicForecast(grade: grade) }
                transcriptSection
                Section {
                    controls
                    let visible = list.filter { filter == nil || $0.status == filter }
                    if visible.isEmpty {
                        Text("没有符合条件的评分项目。可添加作业、测验、考试或项目，也可从 CSV 导入。")
                            .foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(visible) { item in
                        AcademicAssessmentRow(context: context, item: item, grade: grade)
                            .id(item.id)
                            .listRowBackground(
                                item.id == context.nav.selection ? Color.accentColor.opacity(0.12) : Color.clear)
                    }
                }
            }
            .listStyle(.inset)
            .onChange(of: context.nav.selection, initial: true) { _, id in
                guard let id, list.contains(where: { $0.id == id }) else { return }
                filter = nil
                Task { @MainActor in
                    await Task.yield()
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func summary(_ grade: AcademicGrade) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(course.title).font(.title2.bold()).lineLimit(2)
                Spacer()
                Button("评分规则…") { context.present(.school(school)) }
                Button("调整目标与权重…") { context.present(.course(course)) }
            }
            if let official = course.officialGrade, let band = official.band(in: school) {
                HStack(alignment: .firstTextBaseline) {
                    Label("学校公布", systemImage: "checkmark.seal")
                    if let percent = official.percent {
                        Text(AcademicFormat.percent(percent)).font(.title2.weight(.medium))
                    }
                    Text(band.mark + " · " + AcademicFormat.number(band.points) + " 绩点")
                        .font(.headline)
                }
                Text("按学校公布的等级或总评计算 GPA，原有评分项目仅供对照。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if course.officialGrade == nil || grade.current != nil {
                earned(grade)
            }
        }
        .padding(.vertical, 10)
    }

    private func earned(_ grade: AcademicGrade) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(course.officialGrade == nil ? "当前成绩" : "项目折算").foregroundStyle(.secondary)
                Text(AcademicFormat.percent(grade.current)).font(.title2.weight(.medium)).monospacedDigit()
                    .accessibilityIdentifier("academics.current")
                if let band = grade.band {
                    Text("\(band.mark) · \(AcademicFormat.number(band.points)) 绩点")
                }
                Spacer()
                Text("目标 " + AcademicFormat.percent(course.targetPercent)).font(.headline)
            }
            Text(
                "\(grade.mode.label) · 已计入 \(grade.includedCount) 项 · 待定 \(grade.pendingCount) 项 · 不计分 \(grade.excludedCount) 项"
            )
            .font(.callout).foregroundStyle(.secondary)
            Text(school.absenceCountsAsZero ? "缺考按零分计入。免除不计分。" : "缺考与免除均不计分。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var transcriptSection: some View {
        let byTerm = AcademicTranscript(record: context.record, school: school, termID: term.id)
        let cumulative = AcademicTranscript(record: context.record, school: school)
        return DisclosureGroup(isExpanded: $transcript) {
            HStack {
                Text("课程")
                Spacer()
                Text("学分").frame(width: 72, alignment: .trailing)
                Text("当前成绩").frame(width: 90, alignment: .trailing)
                Text("等级").frame(width: 50)
                Text("绩点").frame(width: 50)
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(byTerm.rows) { row in
                HStack {
                    Button(row.course.title) { context.choose(row.course) }.buttonStyle(.link)
                    Spacer()
                    Text(AcademicFormat.number(row.course.credits)).frame(width: 72, alignment: .trailing)
                    Text(row.percent.map { AcademicFormat.percent($0) } ?? "—").frame(
                        width: 90, alignment: .trailing)
                    Text(row.band?.mark ?? "—").frame(width: 50)
                    Text(row.band.map { AcademicFormat.number($0.points) } ?? "—").frame(width: 50)
                }
                .padding(.vertical, 3).monospacedDigit()
            }
            Text(
                "计入学分 · 本学期 \(AcademicFormat.number(byTerm.credits)) · 本校累计 \(AcademicFormat.number(cumulative.credits))"
            )
            .font(.callout).monospacedDigit()
            Text("GPA 按已出成绩课程的学分加权。零学分与尚无成绩的课程不进入计算。等级按舍入前的成绩匹配。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } label: {
            HStack {
                Text(term.title + " · 成绩单").font(.headline).lineLimit(1)
                Spacer()
                Text("学期 GPA " + gpa(byTerm))
                Text("本校累计 " + gpa(cumulative))
            }
            .monospacedDigit()
        }
        .padding(.vertical, 8)
    }

    private func gpa(_ data: AcademicTranscript) -> String {
        guard let gpa = data.gpa else { return "—" }
        return AcademicFormat.number(gpa) + (data.provisional ? "（暂估）" : "")
    }

    private var controls: some View {
        HStack {
            Picker("状态", selection: $filter) {
                Text("全部状态").tag(nil as AcademicAssessment.Status?)
                ForEach(AcademicAssessment.Status.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            .labelsHidden().fixedSize()
            Spacer()
            Button("添加评分项目…") { context.addAssessment(course) }
                .accessibilityIdentifier("academics.addAssessment")
        }
        .padding(.vertical, 5)
    }
}

private struct AcademicAssessmentRow: View {
    let context: AcademicContext
    let item: AcademicAssessment
    let grade: AcademicGrade

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).lineLimit(2)
                HStack {
                    Text(item.kind.label)
                    if grade.mode == .relative { Text("权重 " + AcademicFormat.number(item.weight)) }
                    if let due = item.due { Text(AcademicFormat.day(due)) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let due = item.due, item.status == .notSubmitted {
                    AcademicCountdown(due: due, exam: item.kind == .exam)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.status.label)
                if let score = item.score {
                    Text(AcademicFormat.number(score) + " / " + AcademicFormat.number(item.possible))
                        .font(.headline).monospacedDigit()
                } else if let forecast = item.predictedScore {
                    Text("预估 " + AcademicFormat.number(forecast)).foregroundStyle(.secondary)
                }
            }
            Button("编辑…") { context.present(.assessment(item)) }
                .accessibilityLabel("编辑 " + item.title)
            Menu {
                actions
            } label: {
                Label("评分项目操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .contextMenu { actions }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var actions: some View {
        Button("编辑项目…") { context.present(.assessment(item)) }
        if item.status == .notSubmitted {
            Button("标为已提交待评分") {
                context.session.updateLearning(
                    "提交评分项目",
                    { records in
                        guard let index = records.academics.assessments.firstIndex(of: item) else {
                            throw context.stale
                        }
                        records.academics.assessments[index].status = .submitted
                    })
            }
        }
        if let due = item.due {
            Button("在日历中查看") {
                context.nav.day = due
                context.nav.selection = item.id
                context.nav.page = .calendar
            }
        }
        if let id = item.blockID { Button("回到原文") { context.session.openStudySource(id) } }
        Button("为此项开始专注…") { context.present(.timer(item.courseID, item.id)) }.disabled(context.record.timer != nil)
        Button("制作复习卡片…") { context.present(.card(item.id, item.title, item.blockID)) }
        Button("复制评分项目编号") { context.copyIdentifier(item.id) }
    }
}

/// Scenario changes are local to this view. Moving a slider need not sort the
/// entire gradebook or rebuild the school and term transcripts.
private struct AcademicForecast: View {
    let grade: AcademicGrade
    @State private var scenario: Double = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(targetDescription(grade.target)).font(.headline)
                .accessibilityIdentifier("academics.required")
            if let remaining = grade.remainingPercent, remaining > 0 {
                Text(
                    "剩余权重 \(AcademicFormat.percent(remaining))，总评范围 \(AcademicFormat.percent(grade.minimum)) 至 \(AcademicFormat.percent(grade.maximum))。"
                )
                .monospacedDigit()
                if !grade.unlistedCategories.isEmpty {
                    let labels = grade.unlistedCategories.map(\.label).joined(separator: "、")
                    Label("尚未登记的类别已预留权重 · " + labels, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                }
                if grade.pendingCount > grade.explicitPredictionCount || !grade.unlistedCategories.isEmpty {
                    HStack {
                        Text("其余项目假设得分率")
                        Slider(value: $scenario, in: 0...100, step: 1)
                            .accessibilityLabel("其余待定项目假设得分率")
                        Text(AcademicFormat.percent(scenario)).monospacedDigit().frame(
                            width: 52, alignment: .trailing)
                    }
                }
                Text("预测总评 " + AcademicFormat.percent(grade.projected(assuming: scenario)))
                    .font(.headline).monospacedDigit()
                Text("按已登记项目计算。预测优先使用 \(grade.explicitPredictionCount) 项单独预估分。目标反推按全部待定权重计算。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
    }

    private func targetDescription(_ target: AcademicGrade.Target) -> String {
        switch target {
        case .unknown: return "还没有可用于计算的评分项目。"
        case .secured: return "按目前登记的权重，已达到目标。"
        case .impossible: return "按目前登记的权重，剩余项目即使满分也无法达标。"
        case .needed(let required):
            let minimum = (required * 100 - 1e-10).rounded(.up) / 100
            return "剩余项目加权平均至少需要 " + AcademicFormat.percent(minimum)
        }
    }
}
