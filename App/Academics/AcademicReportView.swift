import Charts
import Foundation
import StudyStore
import SwiftUI

struct AcademicReportView: View {
    let context: AcademicContext
    @State private var range = AcademicReport.Range.week
    @State private var date = Date.now
    @State private var termID: UUID?
    @State private var courseID: UUID?
    @State private var report: AcademicReport?
    @State private var table = false
    @Environment(\.calendar) private var calendar

    private struct ReportRequest: Equatable, Sendable {
        let revision: UUID?
        let generation: UUID?
        let reviews: Int
        let termID: UUID?
        let interval: DateInterval?
        let ids: Set<UUID>?
        let calendar: Calendar
    }

    private var selectedTerm: AcademicTerm? {
        context.record.terms.first { $0.id == termID } ?? context.term ?? context.record.terms.first
    }
    private var courses: [AcademicCourse] {
        let selected = selectedTerm?.id
        return context.record.courses.filter { range != .term || $0.termID == selected }
    }

    private var request: ReportRequest {
        let period = AcademicReport.period(range, at: date, term: selectedTerm, calendar: calendar)
        let ids: Set<UUID>?
        if let courseID, courses.contains(where: { $0.id == courseID }) {
            ids = [courseID]
        } else if range == .term {
            ids = Set(courses.map(\.id))
        } else {
            ids = nil
        }
        return ReportRequest(
            revision: context.session.learningRevision, generation: context.session.snapshot?.generation,
            reviews: context.session.personal.reviewEvents.count,
            termID: range == .term && courseID == nil ? selectedTerm?.id : nil,
            interval: period, ids: ids, calendar: calendar)
    }

    var body: some View {
        let input = request
        VStack(spacing: 0) {
            controls
            Divider()
            if input.interval == nil {
                ContentUnavailableView(
                    "请选择学期", systemImage: "calendar",
                    description: Text("可在课程页面建立学校与学期。"))
            } else if let report {
                List {
                    overview(report)
                    chart(report)
                    details(report)
                    performance(report)
                }
                .listStyle(.inset)
            } else {
                Spacer()
                ProgressView("汇总学习时间")
                Spacer()
            }
        }
        .task(id: input) {
            report = nil
            guard let period = input.interval else { return }
            let record = context.record, catalog = context.session.catalog, personal = context.session.personal
            let worker = Task.detached(priority: .userInitiated) {
                AcademicReport(
                    record: record, period: period, now: .now,
                    calendar: input.calendar, courseIDs: input.ids, catalog: catalog, personal: personal,
                    termID: input.termID)
            }
            let value = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled { report = value }
        }
    }

    private var controls: some View {
        let labels = context.courseLabels
        return VStack(spacing: 8) {
            Picker("报告范围", selection: $range) {
                ForEach(AcademicReport.Range.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 435)
            .onChange(of: range) { _, _ in courseID = nil }
            HStack(spacing: 12) {
                if range == .term {
                    Picker(
                        "学期",
                        selection: Binding(
                            get: { selectedTerm?.id },
                            set: {
                                termID = $0; courseID = nil
                            }
                        )
                    ) {
                        if context.record.terms.isEmpty { Text("暂无学期").tag(nil as UUID?) }
                        ForEach(context.record.terms) { term in
                            let school = context.record.schools.first { $0.id == term.schoolID }
                            Text((school?.title ?? "") + " › " + term.title).tag(Optional(term.id))
                        }
                    }
                } else {
                    DatePicker("包含日期", selection: $date, displayedComponents: .date)
                    Button("今天") { date = .now }
                }
                Spacer()
                Picker("课程", selection: $courseID) {
                    Text(range == .term ? "本学期全部课程" : "全部课程与独立练习").tag(nil as UUID?)
                    ForEach(courses) { Text(labels[$0.id] ?? $0.title).tag(Optional($0.id)) }
                }
                .frame(maxWidth: 255)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func overview(_ data: AcademicReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(
                    AcademicFormat.day(data.period.start) + " – "
                        + AcademicFormat.day(data.period.end.addingTimeInterval(-1))
                )
                .font(.headline)
                Spacer()
                Button("导出报告…") {
                    let copy = reportText(data)
                    context.exportPrivate(range.label, extension: "txt") { Data(copy.utf8) }
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("学习时长")
                Text(AcademicFormat.duration(data.totalSeconds)).font(.title.weight(.medium)).monospacedDigit()
                Spacer()
                Text("共学习 \(data.activeDays) 天")
            }
            Text("按实际记录的时段统计，跨天拆分，重叠的专注与已完成课程只计一次。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 10)
    }

    private func chart(_ data: AcademicReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("学习趋势 · 分钟").font(.headline)
            if data.totalSeconds == 0 {
                Text("本期还没有已完成的课程或专注记录。").foregroundStyle(.secondary)
            } else {
                Chart(data.history) { slice in
                    BarMark(
                        x: .value("时间", slice.start, unit: data.granularity),
                        y: .value("学习分钟", slice.seconds / 60)
                    )
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(AcademicFormat.day(slice.start))
                    .accessibilityValue(AcademicFormat.duration(slice.seconds))
                }
                .frame(height: 145)
                DisclosureGroup("按日期查看", isExpanded: $table) {
                    ForEach(data.history) { slice in
                        LabeledContent(
                            AcademicFormat.day(slice.start),
                            value: AcademicFormat.duration(slice.seconds)
                        ).monospacedDigit()
                    }
                }
            }
        }
        .padding(.vertical, 10)
    }

    private func details(_ data: AcademicReport) -> some View {
        Section("专注与课业") {
            LabeledContent("净专注时间", value: AcademicFormat.duration(data.focusSeconds))
            LabeledContent("专注记录", value: "\(data.focusCount) 次")
            LabeledContent("净专注占计时比例", value: AcademicFormat.percent(data.focusRatio.map { $0 * 100 }))
            Text("按净专注时间除以含暂停的计时总时长计算。重叠计时先合并。")
                .font(.callout).foregroundStyle(.secondary)
            LabeledContent("已消耗课时", value: AcademicFormat.number(data.attendedUnits))
            LabeledContent(
                "安排",
                value: "已完成 \(data.completedSessions) · 计划中 \(data.pendingSessions) · 缺席 \(data.missedSessions)")
        }
    }

    private func performance(_ data: AcademicReport) -> some View {
        Section("成绩与正文复习") {
            if let transcript = data.transcript {
                LabeledContent("学期 GPA", value: gradeSummary(transcript))
            }
            LabeledContent("本期到期项目", value: "\(data.dueItems) 项 · 已评分 \(data.assessed) · 待评分 \(data.submitted)")
            LabeledContent("未完成", value: "逾期未交 \(data.overdue) · 缺考 \(data.absent)")
            LabeledContent("正文复习", value: "\(data.subjects) 个内容块 · 复习 \(data.reviews) 次 · 需巩固 \(data.difficult) 次")
            Text("需巩固按“再来一次”与“费力”的反馈次数统计。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func gradeSummary(_ item: AcademicTranscript) -> String {
        let number = item.gpa.map(AcademicFormat.number) ?? "—"
        let note = item.provisional && item.gpa != nil ? "（暂估）" : ""
        return number + note + " · 计入 " + AcademicFormat.number(item.credits) + " 学分"
    }

    private func reportText(_ data: AcademicReport) -> String {
        let title =
            courseID.flatMap { context.courseLabels[$0] }
            ?? (range == .term ? selectedTerm?.title ?? "" : "全部课程与独立练习")
        let proportion = AcademicFormat.percent(data.focusRatio.map { $0 * 100 })
        var text = """
            ReviewPlan \(range.label) · \(title)
            \(AcademicFormat.day(data.period.start)) – \(AcademicFormat.day(data.period.end.addingTimeInterval(-1)))

            学习 \(AcademicFormat.duration(data.totalSeconds))，共 \(data.activeDays) 天
            专注 \(data.focusCount) 次，净专注 \(AcademicFormat.duration(data.focusSeconds))，占计时总时长 \(proportion)
            已用 \(AcademicFormat.number(data.attendedUnits)) 课时
            已完成 \(data.completedSessions) 次，计划中 \(data.pendingSessions) 次，缺席 \(data.missedSessions) 次
            本期到期 \(data.dueItems) 项，已评分 \(data.assessed) 项，待评分 \(data.submitted) 项，逾期未交 \(data.overdue) 项，缺考 \(data.absent) 项
            正文复习涉及 \(data.subjects) 个内容块，共 \(data.reviews) 次，其中需巩固 \(data.difficult) 次
            """
        if let transcript = data.transcript { text += "\n学期 GPA " + gradeSummary(transcript) }
        text += "\n\n各时段学习时长（重叠时段已合并）"
        for slice in data.history {
            text += "\n\(AcademicFormat.day(slice.start))    \(AcademicFormat.duration(slice.seconds))"
        }
        return text + "\n"
    }
}
