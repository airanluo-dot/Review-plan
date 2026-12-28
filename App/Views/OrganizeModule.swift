import AppKit
import StudyCore
import StudyStore
import SwiftUI

struct OrganizeModule: View {
    let session: Session
    let moduleID: UUID
    @State private var copy = false
    @State private var target: UUID?
    @State private var search = ""
    @State private var plan: ModuleTransfer?
    @State private var failure: String?
    @State private var checking = false

    private struct Request: Equatable {
        let target: UUID?
        let copy: Bool
        let generation: UUID?
    }

    private var source: Lesson? {
        session.catalog?.lessons.first { $0.modules.contains(where: { $0.id == moduleID }) }
    }

    private var destinations: [Lesson] {
        let current = source?.id
        return (session.catalog?.lessons ?? []).filter {
            (copy || $0.id != current) && (search.isEmpty || $0.path.localizedStandardContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("整理模块").font(.title2.bold())
            Text(source?.modules.first(where: { $0.id == moduleID })?.title ?? "模块已移除")
                .lineLimit(2).textSelection(.enabled)
            Picker("处理方式", selection: $copy) {
                Text("移动模块").tag(false)
                Text("复制为独立模块").tag(true)
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("module.transfer.action")
            TextField("搜索目标课次、单元或课程", text: $search)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("module.transfer.search")
            List(destinations, selection: $target) { lesson in
                HStack {
                    Label(lesson.title, systemImage: "book")
                    Spacer()
                    Text(lesson.course.title + " / " + lesson.unit.title)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle()).tag(lesson.id)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("module.transfer.target." + lesson.id.uuidString)
            }
            .listStyle(.inset)
            .frame(minHeight: 140)
            .overlay {
                if destinations.isEmpty {
                    Text(copy ? "没有匹配的课次" : "请选择其他课次，或改为复制。").foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("目标课次")
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            } else if checking {
                ProgressView("正在核对原件和引用…").controlSize(.small)
            } else if let plan {
                VStack(alignment: .leading, spacing: 6) {
                    Text("目标文件").font(.headline)
                    Text(plan.destination).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    let copies = plan.originals.filter(\.keepingSource).count
                    let renamed = plan.originals.filter {
                        ($0.from as NSString).lastPathComponent != ($0.to as NSString).lastPathComponent
                    }
                    if copy {
                        Text("创建新模块和 \(copies) 份独立附件，不继承原模块的备注和复习记录。")
                    } else {
                        Text("保留模块编号和私人记录。移动 \(plan.originals.count - copies) 份专用附件，为 \(copies) 份共享附件创建副本。")
                    }
                    if !plan.downloads.isEmpty {
                        Text("需要先下载 \(plan.downloads.count) 份原件。").foregroundStyle(.secondary)
                    }
                    if !renamed.isEmpty {
                        DisclosureGroup("有 \(renamed.count) 个同名附件，新文件将自动改名并更新链接") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(renamed, id: \.from) { entry in
                                        Text(entry.to).textSelection(.enabled)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 84)
                        }
                    }
                }.font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("选择目标课次后，可以先核对文件名和相关附件。").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button(copy ? "创建副本" : "移动") {
                    if let plan { session.applyModuleTransfer(plan) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(checking || plan == nil || !session.writable)
                    .accessibilityIdentifier("module.transfer.confirm")
            }
        }
        .padding(22).frame(minWidth: 568, idealWidth: 624, minHeight: 454, idealHeight: 550)
        .onChange(of: copy) { _, next in
            if !next && target == source?.id { target = nil } else if next && target == nil { target = source?.id }
        }
        .onChange(of: search) { _, _ in
            if let target, !destinations.contains(where: { $0.id == target }) { self.target = nil }
        }
        .task(id: Request(target: target, copy: copy, generation: session.snapshot?.generation)) {
            plan = nil
            failure = nil
            checking = false
            guard let library = session.library, let target else { return }
            checking = true
            do {
                let result = try await library.planModuleTransfer(moduleID, to: target, duplicating: copy)
                try Task.checkCancellation()
                plan = result
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            checking = false
        }
    }
}

extension Session {
    func applyModuleTransfer(_ plan: ModuleTransfer) {
        guard let library else { return }
        panel = nil
        perform(plan.duplicating ? "创建独立模块" : "移动模块") {
            guard await self.flush() else { throw SyncIssue.changed }
            if !plan.downloads.isEmpty {
                try await self.materialize(
                    plan.downloads, protectingLessons: [plan.sourceLesson, plan.destinationLesson])
            }
            let value = try await library.transferModule(plan)
            self.accept(value)
            guard let destination = value.catalog.lessons.first(where: { $0.id == plan.destinationLesson }),
                let module = destination.modules.first(where: { $0.path == plan.destination })
            else { return }
            self.scope = destination.isInbox ? .inbox : .course(destination.course.id)
            self.select([destination.id])
            self.selectModule(module.id)
        }
    }

    func duplicateFolder(_ id: UUID) {
        let lessons = Set(
            (catalog?.lessons ?? []).filter { $0.course.id == id || $0.unit.id == id || $0.id == id }.map(\.id))
        let needed = onlinePaths(in: lessons)
        if !needed.isEmpty {
            let alert = NSAlert()
            alert.messageText = "复制前需要下载 \(needed.count) 份原件"
            alert.informativeText = "会创建独立文件和新的内容编号。原文件与私人学习记录会保留。"
            alert.addButton(withTitle: "下载并复制")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        change("复制为独立资料") { library in
            if !needed.isEmpty { try await self.materialize(needed, protectingLessons: lessons) }
            return try await library.duplicate(id)
        }
    }
}
