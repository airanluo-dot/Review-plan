import Charts
import Foundation
import StudyStore
import SwiftUI

struct EnglishTrends: View {
    let session: Session
    let navigation: EnglishNavigation
    let projection: EnglishProjection
    private enum Metric: String, CaseIterable {
        case volume = "作答次数", accuracy = "答对比例（%）", response = "平均用时（秒）", again = "重练次数"

        func value(_ scores: EnglishPerformance) -> Double? {
            switch self {
            case .volume: Double(scores.attempts)
            case .accuracy: scores.accuracy.map { $0 * 100 }
            case .response: scores.meanResponse
            case .again: Double(scores.again)
            }
        }
    }

    private struct Point: Identifiable {
        let id: Date
        let value: Double
    }

    @State private var period = EnglishStatistics.Period.week
    @State private var metric = Metric.volume
    @State private var course: UUID?
    @State private var selectedLesson: UUID?
    @State private var report: Summary?
    @State private var issue: String?
    @State private var offset = 0

    private struct Query: Equatable {
        let projection: UUID
        let period: EnglishStatistics.Period
        let course: UUID?
        let lesson: UUID?
    }

    private struct Summary: Sendable {
        let statistics: EnglishStatistics
        let needsPractice: [EnglishWord]
    }

    private var query: Query {
        .init(projection: projection.id, period: period, course: course, lesson: selectedLesson)
    }

    var body: some View {
        let current = query
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    EnglishPlacement(course: $course, lesson: $selectedLesson, catalog: session.catalog)
                    Picker("分组", selection: $period) {
                        ForEach(EnglishStatistics.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if let issue {
                    Text(issue).foregroundStyle(.red)
                } else if let report {
                    performance(report.statistics)
                    stages(report.statistics)
                    if !report.statistics.trend.isEmpty { history(report.statistics.trend) }
                    if !report.needsPractice.isEmpty { weakWords(report.needsPractice) }
                } else {
                    ProgressView("正在统计…")
                }
            }.frame(maxWidth: 800, alignment: .leading).padding(22).frame(maxWidth: .infinity)
        }
        .task(id: current) { await load(current) }
    }

    private func performance(_ stats: EnglishStatistics) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("练习表现").font(.title2.bold())
            if stats.total.attempts == 0 {
                Text("当前范围没有练习记录。开始一轮练习后可以查看答对比例和用时。")
                    .foregroundStyle(.secondary)
                Button("开始练习") { navigation.practise(nil) }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                    GridRow {
                        Text("题型")
                        Text("作答")
                        Text("答对比例")
                        Text("平均用时")
                        Text("需重练")
                    }.font(.subheadline.weight(.semibold))
                    ForEach(EnglishPractice.allCases, id: \.self) { mode in
                        if let score = stats.byMode[mode] { row(mode.label, score) }
                    }
                    Divider()
                    row("全部", stats.total)
                }.monospacedDigit()
                Text("看词忆义和看义忆词采用自评，不计入答对比例或平均用时。时长和次数仅统计个人词库练习。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ name: String, _ value: EnglishPerformance) -> some View {
        GridRow {
            Text(name)
            Text("\(value.attempts)")
            Text(percent(value.accuracy))
            Text(value.meanResponse.map { $0.formatted(.number.precision(.fractionLength(1))) + " 秒" } ?? "—")
            Text("\(value.again)")
        }
    }

    private func stages(_ stats: EnglishStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("掌握与遗忘").font(.headline)
            let total = max(1, stats.stages.values.reduce(0, +))
            ForEach(EnglishStage.allCases, id: \.self) { stage in
                let count = stats.stages[stage, default: 0]
                HStack {
                    Text(stage.rawValue).frame(width: 72, alignment: .leading)
                    ProgressView(value: Double(count), total: Double(total))
                    Text("\(count)").monospacedDigit().frame(minWidth: 32, alignment: .trailing)
                }.accessibilityElement(children: .combine)
            }
            Text("今天到期及逾期 \(stats.due.count) 个，其中逾期 \(stats.overdue) 个。")
            Text("阶段参考练习、关联的课程反馈和实际经过时间，仅用于安排复习。已归档词不计入阶段，历史练习仍保留。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func history(_ buckets: [EnglishStatistics.Bucket]) -> some View {
        let end = max(0, buckets.count - offset)
        let begin = max(0, end - 16)
        let shown = Array(buckets[begin..<end])
        let values = shown.compactMap { bucket in
            metric.value(bucket.value).map { Point(id: bucket.id, value: $0) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("长期趋势").font(.headline)
                Spacer()
                Button("较早时段", systemImage: "chevron.left") { offset += 16 }.disabled(begin == 0)
                Button("较近时段", systemImage: "chevron.right") { offset = max(0, offset - 16) }
                    .disabled(offset == 0)
            }
            Picker("趋势指标", selection: $metric) {
                ForEach(Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if values.isEmpty {
                Text("这个时段没有可统计的客观题。").font(.callout).foregroundStyle(.secondary)
            } else {
                Chart(values) { point in
                    BarMark(
                        x: .value("时段开始", point.id),
                        y: .value("数值", point.value)
                    )
                    .accessibilityLabel(point.id.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(
                        metric.rawValue + point.value.formatted(.number.precision(.fractionLength(0...1))))
                }.frame(height: 160)
            }
            DisclosureGroup("分时段明细") {
                ForEach(shown.reversed()) { bucket in
                    HStack {
                        Text(bucket.id, style: .date)
                        Spacer()
                        Text("\(bucket.value.attempts) 次")
                        Text("答对 " + percent(bucket.value.accuracy))
                        Text("重练 \(bucket.value.again) 次")
                    }.monospacedDigit().padding(.vertical, 2)
                }
            }
            Text("仅显示有作答的时段，日期为本机日历中该时段的开始日。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func weakWords(_ words: [EnglishWord]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("优先巩固").font(.headline)
                Spacer()
                Button("练习这些词") { navigation.practise(words) }
            }
            ForEach(words) { word in
                if let value = projection.memory[word.id] {
                    HStack {
                        Button(word.term) { navigation.openWord(word) }.buttonStyle(.link)
                        Spacer()
                        Text("遗忘 \(value.lapses) 次")
                        Text("建议 " + value.due.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func percent(_ value: Double?) -> String {
        value.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—"
    }

    private func load(_ input: Query) async {
        issue = nil
        report = nil
        offset = 0
        let catalog = session.catalog
        let data = session.learning.english, index = projection
        let task = Task.detached(priority: .utility) {
            let now = Date()
            let lessons = catalog?.lessons ?? []
            let courses = Dictionary(lessons.map { ($0.id, $0.course.id) }, uniquingKeysWith: { first, _ in first })
            let words = data.words.filter { word in
                guard input.course != nil || input.lesson != nil else { return true }
                return word.sources.contains { source in
                    let course = source.lessonID.flatMap { courses[$0] } ?? source.courseID
                    return (input.course == nil || input.course == course)
                        && (input.lesson == nil || input.lesson == source.lessonID)
                }
            }
            let stats = try EnglishStatistics(
                words: words, attempts: data.attempts, memory: index.memory, now: now, period: input.period)
            let weak = words.filter {
                !$0.archived && EnglishStage.stage(index.memory[$0.id], now: now) == .lapsing
            }.sorted {
                (index.memory[$0.id]?.recallEstimate(at: now) ?? 1)
                    < (index.memory[$1.id]?.recallEstimate(at: now) ?? 1)
            }
            return Summary(statistics: stats, needsPractice: Array(weak.prefix(25)))
        }
        let value = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled else { return }
        switch value {
        case .success(let summary): report = summary
        case .failure(let error): issue = error.localizedDescription
        }
    }
}
