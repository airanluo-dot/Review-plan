import Foundation
import StudyStore
import SwiftUI

enum AcademicFormat {
    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func percent(_ value: Double?) -> String {
        value.map { number($0) + "%" } ?? "未确定"
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes == 0 { return "\(Int(seconds)) 秒" }
        let hours = minutes / 60, remainder = minutes % 60
        if hours == 0 { return "\(minutes) 分钟" }
        return remainder == 0 ? "\(hours) 小时" : "\(hours) 小时 \(remainder) 分钟"
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    static func time(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    static func weekday(_ day: Int) -> String { ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][day - 1] }

    static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
    static func moment(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
    static func hour(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}

extension AcademicTopic.Kind {
    var label: String {
        switch self {
        case .unit: "单元"
        case .chapter: "章节"
        case .lesson: "课次"
        case .concept: "知识点"
        }
    }
    var symbol: String {
        switch self {
        case .unit: "folder"
        case .chapter: "book.closed"
        case .lesson: "doc.text"
        case .concept: "lightbulb"
        }
    }
}

extension AcademicWeighting {
    var label: String {
        switch self {
        case .points: "累计分值"
        case .relative: "项目权重"
        case .categories: "类别权重"
        }
    }
    var hint: String {
        switch self {
        case .points: "实得分总和除以满分总和。"
        case .relative: "各项目得分率按相对权重平均。权重为 0 的项目不计分。"
        case .categories: "同一类别内累计分值，再按类别权重平均。权重为 0 的类别不计分。"
        }
    }
}

extension AcademicAssessment.Kind {
    var label: String {
        switch self {
        case .homework: "作业"
        case .quiz: "测验"
        case .exam: "考试"
        case .project: "项目"
        case .other: "其他"
        }
    }
}

extension AcademicAssessment.Status {
    var label: String {
        switch self {
        case .notSubmitted: "未提交"
        case .submitted: "已提交待评分"
        case .graded: "已评分"
        case .absent: "缺考"
        case .exempt: "免除"
        }
    }
}

extension AcademicSession.Kind {
    var label: String {
        switch self {
        case .lesson: "上课"
        case .makeup: "补课"
        case .study: "自习"
        }
    }

    var symbol: String {
        switch self {
        case .lesson: "graduationcap"
        case .makeup: "calendar.badge.plus"
        case .study: "book"
        }
    }
}

extension AcademicSession.Status {
    var label: String {
        switch self {
        case .planned: "已安排"
        case .completed: "已完成"
        case .postponed: "已延期"
        case .missed: "缺席"
        case .cancelled: "已取消"
        }
    }
}

extension AcademicReport.Range {
    var label: String {
        switch self {
        case .week: "周报"
        case .month: "月报"
        case .term: "学期报告"
        case .year: "年度报告"
        }
    }
}

extension AcademicFocus.Origin {
    var label: String {
        switch self {
        case .manual: "补记"
        case .timer: "专注计时"
        case .mathematics: "数学训练"
        case .english: "英语训练"
        }
    }
}

extension AcademicTransfer {
    var label: String {
        switch self {
        case .grades: "评分明细 CSV"
        case .timetable: "课程表 CSV"
        case .transcript: "学校成绩单 CSV"
        case .archive: "完整学业数据 JSON"
        }
    }
}

struct AcademicCountdown: View {
    let due: Date
    var exam = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let calendar = Calendar.current
            let days =
                calendar.dateComponents(
                    [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)
                ).day ?? 0
            if due < now {
                Label(exam ? "已到开考时间" : "已逾期", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            } else {
                let value = days == 0 ? "今天" : (days == 1 ? "明天" : "还有 \(days) 天")
                Text(value + " · " + AcademicFormat.hour(due)).monospacedDigit()
            }
        }
        .font(.callout)
    }
}
