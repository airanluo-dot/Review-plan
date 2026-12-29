import Foundation
import StudyStore
import SwiftUI

struct AcademicCalendarView: View {
    private enum Scale: String, CaseIterable {
        case day = "日", week = "周", month = "月"
        var unit: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            }
        }
    }
    let context: AcademicContext
    @State private var scale = Scale.month
    @State private var filter: UUID?
    @State private var visibleCount = 12
    @Environment(\.calendar) private var calendar

    private var selected: Date { calendar.startOfDay(for: context.nav.day) }
    private var defaultCourse: AcademicCourse? {
        context.record.courses.first(where: { $0.id == filter }) ?? context.course ?? context.record.courses.first
    }

    private struct Schedule: Sendable {
        let revision: UUID?
        let agenda: AcademicCalendar
        let sessions: [UUID: AcademicSession]
        let assessments: [UUID: AcademicAssessment]
        let upcoming: [AcademicAgendaItem]

        init(_ record: AcademicRecord, revision: UUID?) {
            self.revision = revision
            agenda = AcademicCalendar(record: record)
            sessions = Dictionary(uniqueKeysWithValues: record.sessions.map { ($0.id, $0) })
            assessments = Dictionary(uniqueKeysWithValues: record.assessments.map { ($0.id, $0) })
            upcoming = agenda.items.filter { $0.kind != .session && $0.upcoming }
        }
    }

    @State private var schedule: Schedule?

    var body: some View {
        let revision = context.session.learningRevision
        Group {
            if let schedule, schedule.revision == revision {
                content(schedule)
            } else {
                ProgressView("整理课程安排")
            }
        }
        .task(id: revision) {
            let record = context.record
            let worker = Task.detached(priority: .userInitiated) { Schedule(record, revision: revision) }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled { schedule = result }
        }
    }

    private func content(_ schedule: Schedule) -> some View {
        let agenda = schedule.agenda
        let courses = context.courseLabels
        let sessions = schedule.sessions
        let items = schedule.assessments
        let dates = displayedDays
        let period = DateInterval(
            start: dates.first ?? selected,
            end: calendar.dateInterval(of: .day, for: dates.last ?? selected)?.end ?? selected)
        let buckets = agenda.days(in: period, calendar: calendar, courseID: filter)
        let today = buckets[selected] ?? []
        let pending = filter.map { id in schedule.upcoming.filter { $0.courseID == id } } ?? schedule.upcoming
        return VStack(spacing: 0) {
            navigation
            List {
                if scale != .day {
                    grid(dates, entries: buckets, conflicts: agenda.conflicts)
                }
                Section {
                    HStack {
                        Text(AcademicFormat.day(selected)).font(.headline)
                        Spacer()
                        if let course = defaultCourse {
                            Button("安排课程…") { context.addSession(course, on: selected) }
                                .accessibilityIdentifier("academics.schedule")
                        } else {
                            Button("先建立课程…") { context.addCourse() }
                        }
                    }
                    .padding(.vertical, 4)
                    if today.isEmpty { Text("这一天没有课程或截止事项。").foregroundStyle(.secondary) }
                    ForEach(today) { item in
                        let row = AcademicAgendaRow(
                            context: context, item: item,
                            courseName: courses[item.courseID] ?? "课程", booking: sessions[item.id],
                            work: items[item.id], conflict: agenda.conflicts.contains(item.id))
                        row.listRowBackground(
                            item.id == context.nav.selection ? Color.accentColor.opacity(0.12) : Color.clear)
                    }
                }
                if !pending.isEmpty {
                    Section("待提交与考试倒计时") {
                        ForEach(pending.prefix(visibleCount)) { entry in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title).font(.headline).lineLimit(1)
                                    Text(
                                        (courses[entry.courseID] ?? "课程") + " · " + AcademicFormat.day(entry.start)
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                AcademicCountdown(due: entry.start, exam: entry.kind == .exam)
                                Button("定位") {
                                    context.nav.day = entry.start
                                    context.nav.selection = entry.id
                                    scale = .day
                                }
                                if let assessment = items[entry.id] {
                                    Button("编辑…") { context.present(.assessment(assessment)) }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        if pending.count > visibleCount { Button("显示更多") { visibleCount += 24 } }
                    }
                }
            }
            .listStyle(.inset)
        }
        .onChange(of: context.nav.selection, initial: true) { _, id in
            guard let id, sessions[id] != nil || items[id] != nil else { return }
            if let filter, filter != (sessions[id]?.courseID ?? items[id]?.courseID) { self.filter = nil }
            scale = .day
        }
    }

    private var navigation: some View {
        @Bindable var nav = context.nav
        return HStack(spacing: 8) {
            Button {
                move(-1)
            } label: {
                Image(systemName: "chevron.left")
            }.accessibilityLabel("上一" + scale.rawValue)
            Button("今天") { nav.day = .now }
            Button {
                move(1)
            } label: {
                Image(systemName: "chevron.right")
            }.accessibilityLabel("下一" + scale.rawValue)
            DatePicker("查看日期", selection: $nav.day, displayedComponents: .date).labelsHidden()
            Spacer(minLength: 3)
            AcademicCourseChoice(context: context, selected: $filter).labelsHidden().frame(maxWidth: 170)
            Picker("日历范围", selection: $scale) {
                ForEach(Scale.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("academics.calendar.scale")
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private func move(_ direction: Int) {
        if let next = calendar.date(byAdding: scale.unit, value: direction, to: selected) { context.nav.day = next }
    }

    private var displayedDays: [Date] {
        guard scale != .day, let primary = calendar.dateInterval(of: scale.unit, for: selected),
            let start = calendar.dateInterval(of: .weekOfYear, for: primary.start)?.start,
            let end = calendar.dateInterval(of: .weekOfYear, for: primary.end.addingTimeInterval(-1))?.end
        else { return [selected] }
        var dates: [Date] = []
        var next = start
        while next < end, dates.count < 49 {
            dates.append(next)
            guard let following = calendar.dateInterval(of: .day, for: next)?.end, following > next else { break }
            next = following
        }
        return dates
    }

    private func grid(_ dates: [Date], entries: [Date: [AcademicAgendaItem]], conflicts: Set<UUID>) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 40), spacing: 5), count: 7)
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<7, id: \.self) { index in
                Text(symbols[(calendar.firstWeekday - 1 + index) % 7])
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            ForEach(dates, id: \.self) { date in
                dayButton(date, items: entries[date] ?? [], conflicts: conflicts)
            }
        }
        .padding(.vertical, 8)
    }

    private func dayButton(_ date: Date, items: [AcademicAgendaItem], conflicts: Set<UUID>) -> some View {
        let sameMonth = calendar.isDate(date, equalTo: selected, toGranularity: .month)
        let current = calendar.isDate(date, inSameDayAs: selected)
        let today = calendar.isDateInToday(date)
        let issue = items.contains { conflicts.contains($0.id) }
        let count = scale == .week ? 4 : 1
        return Button {
            context.nav.day = date
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    Text(String(calendar.component(.day, from: date)))
                        .fontWeight(today || current ? .bold : .regular)
                        .foregroundStyle(today ? Color.accentColor : Color.primary)
                    Spacer(minLength: 1)
                    if issue { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    if items.count > count {
                        Text("+\(items.count - count)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ForEach(items.prefix(count)) { item in
                    Text(item.title).font(.caption).lineLimit(1)
                        .foregroundStyle(item.kind == .exam ? Color.orange : Color.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: scale == .week ? 115 : 51, alignment: .topLeading)
            .background(
                current ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay {
                if current { RoundedRectangle(cornerRadius: 6).stroke(.tint, lineWidth: 1.3) }
            }
            .opacity(sameMonth || scale == .week ? 1 : 0.65)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(items.prefix(10).map { AcademicFormat.hour($0.start) + " " + $0.title }.joined(separator: "\n"))
        .accessibilityLabel(AcademicFormat.day(date) + "，\(items.count) 项" + (issue ? "，有时间冲突" : ""))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

private struct AcademicAgendaRow: View {
    let context: AcademicContext
    let item: AcademicAgendaItem
    let courseName: String
    let booking: AcademicSession?
    let work: AcademicAssessment?
    let conflict: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(
                systemName: booking?.kind.symbol ?? (item.kind == .exam ? "pencil.and.list.clipboard" : "calendar")
            )
            .frame(width: 24).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).lineLimit(2)
                Text(courseName + " · " + detail).font(.caption).foregroundStyle(.secondary)
                if let booking, !booking.location.isEmpty {
                    Text(booking.location).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                }
                if conflict {
                    Label("与其他安排冲突", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
            Spacer(minLength: 2)
            if let booking {
                Text(booking.status.label).foregroundStyle(.secondary)
                if booking.status == .planned {
                    Button("完成") { update(booking, status: .completed) }
                }
            } else if let work {
                Text(work.status.label).foregroundStyle(.secondary)
            }
            Button("编辑…") { edit() }.accessibilityLabel("编辑 " + item.title)
            if let booking {
                Menu {
                    actions(booking)
                } label: {
                    Label("调整课程安排", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button("编辑…") { edit() }
            if let booking { actions(booking) }
        }
    }

    private var detail: String {
        if let booking {
            let sameDay = Calendar.current.isDate(item.start, inSameDayAs: item.end)
            let from = sameDay ? AcademicFormat.hour(item.start) : AcademicFormat.moment(item.start)
            let to = sameDay ? AcademicFormat.hour(item.end) : AcademicFormat.moment(item.end)
            return booking.kind.label + " · " + from + " – " + to + (booking.automatic ? " · 自动计划" : "")
        }
        return (item.kind == .exam ? "考试 · " : "截止 · ") + AcademicFormat.hour(item.start)
    }

    @ViewBuilder private func actions(_ slot: AcademicSession) -> some View {
        if slot.status == .planned {
            Button("标为延期") { update(slot, status: .postponed) }
            Button("标为缺席") { update(slot, status: .missed) }
        }
        if [.postponed, .missed].contains(slot.status), slot.kind == .lesson,
            let course = context.record.courses.first(where: { $0.id == slot.courseID })
        {
            Button("安排补课…") { context.addSession(course, on: .now, makeup: slot) }
        }
        Button("重新安排…") {
            var moved = slot
            moved.status = .planned
            context.present(.session(moved))
        }
        Button("开始专注…") { context.present(.timer(slot.courseID, slot.assessmentID)) }
            .disabled(context.record.timer != nil)
        Button("复制安排编号") { context.copyIdentifier(slot.id) }
    }

    private func edit() {
        if let booking { context.present(.session(booking)) }
        if let work { context.present(.assessment(work)) }
    }

    private func update(_ value: AcademicSession, status: AcademicSession.Status) {
        context.session.updateLearning(
            "更新课程安排",
            { records in
                guard let index = records.academics.sessions.firstIndex(of: value) else { throw context.stale }
                records.academics.sessions[index].status = status
                records.academics.sessions[index].automatic = false
            })
    }
}
