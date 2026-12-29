import StudyStore
import SwiftUI

struct MathTopicPicker: View {
    let session: Session
    @Binding var problem: MathProblem
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let records = session.learning.academics
        let titles = Dictionary(uniqueKeysWithValues: records.courses.map { ($0.id, $0.title) })
        let items = records.topics.lazy.filter { topic in
            query.isEmpty || topic.title.localizedStandardContains(query)
                || (titles[topic.courseID]?.localizedStandardContains(query) ?? false)
        }.prefix(150)
        VStack(alignment: .leading, spacing: 10) {
            Text("关联课程知识点").font(.headline)
            TextField("查找课程或知识点", text: $query)
            if records.topics.isEmpty {
                Text("请先在「课程与学业」建立课程目录。题目仍可用自填的知识点名称分类。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if items.isEmpty {
                Text("未找到符合条件的课程知识点。").foregroundStyle(.secondary)
            } else {
                List(Array(items)) { topic in
                    Button {
                        problem.academicTopicID = topic.id
                        if problem.topic.isEmpty || problem.topic == "综合" {
                            problem.topic = String(topic.title.prefix(120))
                        }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(topic.title).font(.headline)
                            Text((titles[topic.courseID] ?? "课程") + " · " + String(topic.id.uuidString.prefix(6)))
                                .font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.frame(height: 220)
                if items.count == 150 { Text("已显示前 150 项，请输入更多关键词。").font(.caption) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(15).frame(width: 330)
    }
}

struct MathTopicReference: View {
    let session: Session
    let problem: MathProblem

    var body: some View {
        if let id = problem.academicTopicID {
            if let item = session.learning.academics.topics.first(where: { $0.id == id }) {
                let mastery = item.blockID.map { session.personal.entry($0).mastery } ?? item.mastery
                Button {
                    session.showStudy(.academics, target: id)
                } label: {
                    Label("课程知识点 · \(item.title) · \(mastery.rawValue)", systemImage: "graduationcap")
                }
                .buttonStyle(.link).accessibilityIdentifier("math.topic.open")
            } else {
                Label("原课程知识点已移除，可在编辑时重新选择。", systemImage: "link.badge.plus")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct MathTopicFilter: View {
    let label: String
    let questions: [MathProblem]
    let academics: AcademicRecord
    @Binding var selection: MathProblem.Group?

    private struct Option: Identifiable {
        let id: MathProblem.Group
        let name: String
    }

    private var options: [Option] {
        let courses = Dictionary(uniqueKeysWithValues: academics.courses.map { ($0.id, $0.title) })
        let topics = Dictionary(uniqueKeysWithValues: academics.topics.map { ($0.id, $0) })
        var seen = Set<MathProblem.Group>()
        var values = [Option]()
        for problem in questions where seen.insert(problem.group).inserted {
            let label: String
            switch problem.group {
            case .tag(let name): label = name
            case .knowledge(let id):
                let topic = topics[id]
                let course = topic.flatMap { courses[$0.courseID] } ?? "原知识点已移除"
                label = (topic?.title ?? problem.topic) + " · " + course + " · " + String(id.uuidString.prefix(6))
            }
            values.append(Option(id: problem.group, name: label))
        }
        return values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let all = options
        Picker(label, selection: $selection) {
            Text("全部").tag(MathProblem.Group?.none)
            ForEach(all) { option in Text(option.name).tag(Optional(option.id)) }
        }
        .onChange(of: all.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }
}
