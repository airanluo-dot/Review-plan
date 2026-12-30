import StudyCore
import StudyStore
import SwiftUI

struct AcademicWorkspace: View {
    let session: Session
    @State private var nav = AcademicNavigation()

    var body: some View {
        @Bindable var navigation = nav
        let context = AcademicContext(session: session, nav: nav)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("学业视图", selection: $navigation.page) {
                    ForEach(AcademicPage.allCases, id: \.self) { page in
                        Text(page.rawValue).tag(page).accessibilityIdentifier("academics.page." + page.rawValue)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 450)
                .accessibilityIdentifier("academics.pages")
                Spacer(minLength: 4)
                if context.record.timer != nil && nav.page != .focus {
                    Button {
                        nav.page = .focus
                    } label: {
                        Label("返回专注计时", systemImage: "timer").labelStyle(.iconOnly)
                    }
                    .help("返回专注计时")
                }
                AcademicAddMenu(context: context)
                AcademicTransferMenu(context: context)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if nav.page == .course || nav.page == .grades {
                if !context.record.schools.isEmpty {
                    AcademicCourseBar(context: context)
                    Divider()
                }
                if let block = nav.pendingBlock {
                    AcademicSourceBanner(context: context, id: block)
                    Divider()
                }
                if let course = context.course, let term = context.term, let school = context.school {
                    if nav.page == .course {
                        AcademicCourseView(context: context, course: course).id(course.id)
                    } else {
                        AcademicGradeView(context: context, course: course, term: term, school: school).id(
                            course.id)
                    }
                } else {
                    AcademicStart(context: context)
                }
            } else {
                switch nav.page {
                case .calendar: AcademicCalendarView(context: context)
                case .plan: AcademicPlanView(context: context)
                case .focus: AcademicFocusView(context: context)
                case .reports: AcademicReportView(context: context)
                default: EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A container identifier here is inherited by ungrouped SwiftUI
        // descendants on macOS. It overwrites the individual controls'
        // identifiers (including the first-course button and transfer menu).
        // Keep accessibility identity on the actionable controls instead.
        .onChange(of: session.studyTarget, initial: true) { _, id in
            if let id { context.reveal(id) }
        }
        .sheet(item: $navigation.sheet) { editor in
            AcademicEditor(context: context, action: editor.action)
                .disabled(session.busy != nil)
        }
    }
}

private struct AcademicAddMenu: View {
    let context: AcademicContext

    var body: some View {
        Menu {
            if let course = context.course {
                Button("评分项目…") { context.addAssessment(course) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("考试…") { context.addAssessment(course, kind: .exam) }
                Button("课程安排…") { context.addSession(course, on: context.nav.day) }
                Button("课程目录项…") { context.present(.topic(.init(courseID: course.id, title: ""))) }
                Button("购买课时…") {
                    context.present(.purchase(.init(courseID: course.id, date: .now, units: 1)))
                }
                Divider()
            }
            Button("可用时间…") { context.addAvailability() }
            Button("补记专注…") { context.addStudyTime() }
            Divider()
            Button("学校…") { context.present(.school(.init(title: ""))) }
            Button("学期…") { context.addTerm() }.disabled(context.school == nil)
            Button("课程…") { context.addCourse() }.disabled(context.term == nil)
        } label: {
            Label("新建学业项目", systemImage: "plus").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().help("新建学业项目")
        .accessibilityIdentifier("academics.add")
    }
}

private struct AcademicCourseBar: View {
    let context: AcademicContext

    var body: some View {
        let labels = context.courseLabels
        HStack(spacing: 10) {
            Menu {
                ForEach(context.record.schools) { school in
                    Button(school.title) { context.choose(school) }
                }
                Divider()
                if let school = context.school {
                    Button("编辑学校与评分规则…") { context.present(.school(school)) }
                }
                Button("新建学校…") { context.present(.school(.init(title: ""))) }
            } label: {
                Label(context.school?.title ?? "学校", systemImage: "building.columns")
            }
            .accessibilityIdentifier("academics.school").help("切换学校或编辑评分规则")
            Menu {
                ForEach(context.terms) { term in
                    Button(term.title) { context.choose(term) }
                }
                Divider()
                if let term = context.term { Button("编辑学期…") { context.present(.term(term)) } }
                Button("新建学期…") { context.addTerm() }
            } label: {
                Label(context.term?.title ?? "新建学期", systemImage: "calendar")
            }
            .accessibilityIdentifier("academics.term").help("切换或编辑学期")
            Menu {
                ForEach(context.courses) { course in
                    Button(labels[course.id] ?? course.title) { context.choose(course) }
                }
                Divider()
                if let course = context.course {
                    Button("编辑课程与目标…") { context.present(.course(course)) }
                    Button("复制课程编号") { context.copyIdentifier(course.id) }
                }
                Button("新建课程…") { context.addCourse() }
            } label: {
                Label(context.course?.title ?? "新建课程", systemImage: "book")
            }
            .disabled(context.term == nil).accessibilityIdentifier("academics.course")
            .help("切换课程、调整学分与成绩目标，或录入学校总评")
        }
        .lineLimit(1).menuStyle(.borderlessButton)
        .padding(.horizontal, 18).padding(.vertical, 10)
    }
}

private struct AcademicStart: View {
    let context: AcademicContext

    var body: some View {
        ContentUnavailableView {
            Label("开始管理课程", systemImage: "graduationcap")
        } description: {
            Text("建立学校、学期与课程，或导入学业 JSON。成绩与计划只进入本资料库的私人记录。")
        } actions: {
            if context.school == nil {
                Button("建立第一门课程…") { context.present(.setup) }
                    .buttonStyle(.glassProminent).accessibilityIdentifier("academics.setup")
            } else if context.term == nil {
                Button("添加学期…") { context.addTerm() }.buttonStyle(.glassProminent)
            } else {
                Button("添加课程…") { context.addCourse() }.buttonStyle(.glassProminent)
            }
        }
    }
}

private struct AcademicEditor: View {
    let context: AcademicContext
    let action: AcademicAction

    @ViewBuilder var body: some View {
        switch action {
        case .setup: AcademicSetup(context: context)
        case .school(let value): AcademicSchoolEditor(context: context, value: value)
        case .term(let value): AcademicTermEditor(context: context, initial: value)
        case .course(let value): AcademicCourseEditor(context: context, value: value)
        case .topic(let value): AcademicTopicEditor(context: context, value: value)
        case .assessment(let value): AcademicAssessmentEditor(context: context, initial: value)
        case .session(let value): AcademicSessionEditor(context: context, value: value)
        case .purchase(let value): AcademicPurchaseEditor(context: context, value: value)
        case .available(let value): AcademicAvailabilityEditor(context: context, value: value)
        case .focus(let value): AcademicFocusEditor(context: context, value: value)
        case .timer(let courseID, let assessmentID):
            AcademicTimerEditor(context: context, courseID: courseID, assessmentID: assessmentID)
        case .preview(let plan): AcademicPlanPreview(context: context, plan: plan)
        case .incoming(let result): AcademicImportView(context: context, result: result)
        case .card(let id, let title, let source):
            AcademicCardEditor(context: context, target: id, prompt: title, source: source)
        }
    }
}

private struct AcademicSourceBanner: View {
    let context: AcademicContext
    let id: UUID

    var body: some View {
        HStack(spacing: 10) {
            Label(context.nav.sourceTitle, systemImage: "link").lineLimit(1).help(context.nav.sourceTitle)
            Spacer()
            if let course = context.course {
                Button("关联知识点…") {
                    context.present(.topic(.init(courseID: course.id, title: context.nav.sourceTitle, blockID: id)))
                }
                Button("添加作业…") {
                    context.present(
                        .assessment(.init(courseID: course.id, title: context.nav.sourceTitle, blockID: id)))
                }
            }
            Button {
                context.nav.pendingBlock = nil
            } label: {
                Label("关闭原文关联提示", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
    }
}
