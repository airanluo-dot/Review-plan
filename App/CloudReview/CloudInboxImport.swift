import StudyCore
import StudyStore
import SwiftUI

@MainActor
struct CloudInboxImport: View {
    let session: Session
    let model: CloudModel
    let intake: VaultIntake
    let manifest: VaultManifest
    let preview: (CloudInboxSource) -> Void
    let complete: (CloudSummary) -> Void

    @State private var names = [String: String]()
    @State private var destination: VaultDestination?
    @State private var editingTarget = false
    @State private var confirming = false

    private var title: String? {
        switch destination {
        case .lesson(let id):
            guard let lesson = session.catalog?.lessons.first(where: { $0.id == id }) else { return nil }
            return [lesson.course.title, lesson.unit.title, lesson.title].joined(separator: " › ")
        case .newLesson(let unit, let lesson):
            guard let unit = session.catalog?.units.first(where: { $0.id == unit }) else { return nil }
            return unit.path + " › " + lesson + "（新课次）"
        case .newCourse(let course, let unit, let lesson):
            return [course, unit, lesson].joined(separator: " › ") + "（新课程）"
        case nil: return nil
        }
    }

    private var unsupported: Bool {
        intake.sourceEntries.contains {
            !ContentPath.attachmentTypes.contains(($0.originalPath as NSString).pathExtension.lowercased())
        }
    }

    private var invalid: Bool {
        unsupported || intake.sourceEntries.contains { !valid($0) }
    }

    private func filename(_ item: VaultSourceEntry) -> String {
        names[item.originalPath] ?? (item.originalPath as NSString).lastPathComponent
    }

    private func valid(_ item: VaultSourceEntry) -> Bool {
        let value = filename(item)
        return !value.contains("/") && !ContentPath.ignored(value)
            && (value as NSString).pathExtension.lowercased()
                == (item.originalPath as NSString).pathExtension.lowercased()
            && (try? ContentPath.validate(value)) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("导入位置").font(.headline)
                    Text(verbatim: title ?? "请选择已有课次，或新建课程和课次。")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        .accessibilityIdentifier("cloud.inbox.destination")
                }
                Spacer()
                Button(title == nil ? "选择位置…" : "更改位置…") { editingTarget = true }
                    .accessibilityIdentifier("cloud.inbox.target")
            }
            Divider()
            Text("原件名称").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(intake.sourceEntries, id: \.claimedRelativePath) { item in
                        entry(item)
                    }
                }.padding(2)
            }
            if unsupported {
                CloudReviewNote(text: "这批原件含不支持的文件类型，已保留领取记录和原件。", warning: true)
            } else if invalid {
                CloudReviewNote(text: "请填写合法文件名，保留原来的扩展名。", warning: true)
            } else {
                Text("同名文件会自动加序号。原件会保留，正文只关联本批文件。再次上传同一份已编号文档时，会另建独立副本。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let binding = model.binding,
                intake.sourceEntries.contains(where: { $0.byteLength > binding.options.gitThreshold })
            {
                CloudReviewNote(text: "较大的普通原件将转入 Git LFS，可能增加仓库所有者的存储和下载用量。")
            }
            HStack {
                Spacer()
                Button("导入到课次…") { confirming = true }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        invalid || title == nil || model.busy || CloudReviewInfo.blocked(model.summary) != nil
                    )
                    .accessibilityIdentifier("cloud.inbox.promote")
                    .confirmationDialog(
                        "将 \(intake.sourceEntries.count) 个文件导入所选课次？",
                        isPresented: $confirming, titleVisibility: .visible
                    ) {
                        Button("确认导入") { promote() }.accessibilityIdentifier("cloud.inbox.promote.confirm")
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("目标为“\(title ?? "")”。课程内容和导入回执会一起提交到 GitHub。只移除本批已经导入的收件箱版本。")
                    }
            }
        }
        .padding(14)
        .onAppear {
            if destination == nil, let selected = session.lesson { destination = .lesson(selected.id) }
        }
        .sheet(isPresented: $editingTarget) {
            InboxDestinationChooser(session: session, destination: $destination)
        }
    }

    private func entry(_ item: VaultSourceEntry) -> some View {
        let file = CloudInboxSource(path: intake.sourcePath(item, in: manifest), version: item.blob)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: item.originalPath)
                    .lineLimit(1).truncationMode(.middle).help(item.originalPath)
                Spacer()
                Text("Git · " + CloudReviewInfo.size(item.byteLength))
                    .monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption)
            HStack {
                Image(
                    systemName: valid(item) ? CloudReviewInfo.symbol(item.originalPath) : "exclamationmark.triangle"
                )
                .foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(
                    "文件名",
                    text: Binding(
                        get: { filename(item) },
                        set: { names[item.originalPath] = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder).accessibilityLabel("导入后的文件名，原名为 \(file.name)")
                .accessibilityIdentifier("cloud.inbox.name")
                Button("预览") { preview(file) }
                    .accessibilityIdentifier("cloud.inbox.previewClaim")
                    .accessibilityLabel("预览 \(file.name)").disabled(model.busy || !file.supported)
            }
        }
    }

    private func promote() {
        guard let destination, title != nil, !invalid else { return }
        let labels = names
        model.run("正在导入原件并核对回执") { coordinator in
            let remaining = try await coordinator.promote(intake, to: destination, names: labels)
            complete(remaining)
        }
    }
}

/// The confirm action uses exactly the visible rows. A previously selected
/// item cannot receive an import after the filter has hidden it.
struct InboxTargetMatches {
    let lessons: [Lesson]
    let units: [Folder]

    init(catalog: Catalog?, query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let allLessons = catalog?.lessons ?? []
        let allUnits = catalog?.units ?? []
        if term.isEmpty {
            lessons = allLessons
            units = allUnits
        } else {
            lessons = allLessons.filter {
                [$0.path, $0.title, $0.unit.title, $0.course.title].contains { $0.localizedStandardContains(term) }
            }
            units = allUnits.filter {
                $0.path.localizedStandardContains(term) || $0.title.localizedStandardContains(term)
            }
        }
    }

    func visibleLesson(_ id: UUID?) -> UUID? {
        guard let id, lessons.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func visibleUnit(_ id: UUID?) -> UUID? {
        guard let id, units.contains(where: { $0.id == id }) else { return nil }
        return id
    }
}

struct InboxDestinationChooser: View {
    private enum Kind: String, CaseIterable {
        case existing = "已有课次"
        case newLesson = "新建课次"
        case newCourse = "新建课程"
    }

    let session: Session
    @Binding var destination: VaultDestination?
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind = .existing
    @State private var selectedLesson: UUID?
    @State private var selectedUnit: UUID?
    @State private var search = ""
    @State private var course = ""
    @State private var unit = ""
    @State private var lesson = ""

    private func valid(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("/") && !ContentPath.ignored(value) && value.utf8.count <= 230
            && (try? ContentPath.validate(value)) != nil
    }

    private func candidate(in matches: InboxTargetMatches) -> VaultDestination? {
        switch kind {
        case .existing:
            guard let selectedLesson = matches.visibleLesson(selectedLesson)
            else { return nil }
            return .lesson(selectedLesson)
        case .newLesson:
            guard let selectedUnit = matches.visibleUnit(selectedUnit),
                valid(lesson)
            else { return nil }
            return .newLesson(unitId: selectedUnit, title: lesson)
        case .newCourse:
            guard valid(course), valid(unit), valid(lesson) else { return nil }
            return .newCourse(course: course, unit: unit, lesson: lesson)
        }
    }

    var body: some View {
        let matches = InboxTargetMatches(catalog: session.catalog, query: search)
        let target = candidate(in: matches)
        VStack(alignment: .leading, spacing: 14) {
            Text("选择导入位置").font(.title2.bold())
            Picker("位置类型", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("cloud.inbox.targetKind")
            if kind != .newCourse {
                TextField(kind == .existing ? "按课程、单元或课次查找" : "查找单元", text: $search)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("cloud.inbox.targetFilter")
                if kind == .existing {
                    let lessons = matches.lessons
                    List(lessons, selection: $selectedLesson) { item in
                        CloudReviewRow(
                            name: item.title, subtitle: item.course.title + " › " + item.unit.title,
                            symbol: "doc.text"
                        )
                        .tag(item.id).accessibilityIdentifier("cloud.inbox.lesson." + item.id.uuidString)
                    }
                    .overlay { if lessons.isEmpty { Text("没有匹配的课次，可以新建课次或课程。").foregroundStyle(.secondary) } }
                } else {
                    let units = matches.units
                    List(units, selection: $selectedUnit) { item in
                        CloudReviewRow(name: item.title, subtitle: item.path, symbol: "folder")
                            .tag(item.id).accessibilityIdentifier("cloud.inbox.unit." + item.id.uuidString)
                    }
                    .overlay { if units.isEmpty { Text("没有匹配的单元，可以新建课程。").foregroundStyle(.secondary) } }
                }
            }
            if kind != .existing {
                Form {
                    if kind == .newCourse {
                        TextField("课程名称", text: $course).accessibilityIdentifier("cloud.inbox.courseName")
                        TextField("单元名称", text: $unit).accessibilityIdentifier("cloud.inbox.unitName")
                    }
                    TextField("课次名称", text: $lesson).accessibilityIdentifier("cloud.inbox.lessonName")
                }
                Text("新名称不能包含路径分隔符、首尾空格或隐藏项。重名时自动加序号。")
                    .font(.caption).foregroundStyle(.secondary)
                if kind == .newCourse {
                    let components = [course, unit, lesson].filter { !$0.isEmpty }
                    Label(
                        components.isEmpty ? "填写新课程、单元和课次的名称" : components.joined(separator: " › "),
                        systemImage: "folder.badge.plus"
                    )
                    .lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cloud.inbox.newPath")
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("选用此位置") {
                    guard let target else { return }
                    destination = target
                    dismiss()
                }.disabled(target == nil).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("cloud.inbox.targetConfirm")
            }
        }
        .padding(20)
        .frame(
            minWidth: 430, idealWidth: 500, minHeight: kind == .newCourse ? 285 : 360,
            idealHeight: kind == .newCourse ? 308 : 470
        )
        .presentationSizing(.fitted)
        .onAppear {
            selectedLesson = session.lesson?.id
            selectedUnit = session.lesson?.unit.id
            switch destination {
            case .lesson(let id): selectedLesson = id
            case .newLesson(let id, let label):
                kind = .newLesson; selectedUnit = id; lesson = label
            case .newCourse(let c, let u, let l):
                kind = .newCourse; course = c; unit = u; lesson = l
            case nil:
                if session.catalog?.lessons.isEmpty != false {
                    kind = session.catalog?.units.isEmpty == false ? .newLesson : .newCourse
                }
            }
        }
        .onChange(of: kind) { _, _ in search = "" }
        .onChange(of: search) { _, _ in
            if kind == .existing { selectedLesson = matches.visibleLesson(selectedLesson) }
            if kind == .newLesson { selectedUnit = matches.visibleUnit(selectedUnit) }
        }
    }
}
