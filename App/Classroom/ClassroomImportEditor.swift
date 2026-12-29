import StudyCore
import StudyStore
import SwiftUI

struct ClassroomImportEditor: View {
    let session: Session
    @State var draft: ClassroomImport
    @State private var selected = 0
    @State private var notice: String?
    @State private var cancel = false
    @State private var input = StudyFormFocus()
    private var document: Binding<ClassroomDocument> { $draft.documents[selected] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(draft.files.isEmpty ? "核对课堂资料" : "预览导入", systemImage: "lock.doc")
                    .font(.title2.bold())
                Spacer()
                if draft.documents.count > 1 {
                    Picker("文件", selection: $selected) {
                        ForEach(draft.documents.indices, id: \.self) { index in
                            Text("\(index + 1) · " + draft.documents[index].title).tag(index)
                        }
                    }.frame(maxWidth: 300).disabled(input.composing)
                }
            }
            Text("仅保存到本库的私人空间，完整备份会包含原件和文字。核对识别结果时不会改动所选文件。")
                .font(.callout).foregroundStyle(.secondary)
            ClassroomDocumentEditor(session: session, document: document)
                .id(document.wrappedValue.id)
            if let message = notice ?? session.error {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if let file = draft.files.first(where: { $0.media.id == document.wrappedValue.mediaID }) {
                    Text(
                        file.media.name + " · "
                            + ByteCountFormatter.string(
                                fromByteCount: file.media.byteCount, countStyle: .file)
                    )
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { cancel = true }.keyboardShortcut(.cancelAction)
                Button(draft.documents.count > 1 ? "保存全部 \(draft.documents.count) 份" : "保存") { save() }
                    .keyboardShortcut(.defaultAction).disabled(input.composing).accessibilityIdentifier(
                        "classroom.save")
            }
        }
        .padding(20).frame(minWidth: 495, idealWidth: 675, minHeight: 385, idealHeight: 535)
        .protectStudyForm(input, in: session, dirty: true)
        .interactiveDismissDisabled().disabled(session.busy != nil)
        .confirmationDialog("放弃未保存的课堂资料？", isPresented: $cancel) {
            Button("放弃更改", role: .destructive) { session.classroom.sheet = nil }
            Button("继续核对", role: .cancel) {}
        }
        .onAppear { session.error = nil }
    }

    private func save() {
        guard input.finishEditing() else { return }
        guard let store = session.library, let base = session.snapshot, let first = draft.documents.first else {
            return
        }
        do {
            var next = base.learning
            if let original = draft.original {
                guard let index = next.classroom.documents.firstIndex(of: original), original.id == first.id else {
                    throw SyncIssue.stalePreview
                }
                next.classroom.documents[index] = first
            } else {
                next.classroom.documents.insert(contentsOf: draft.documents, at: 0)
                next.media.append(contentsOf: draft.files.map(\.media))
            }
            for document in draft.documents {
                if let lesson = document.lessonID, !base.catalog.lessons.contains(where: { $0.id == lesson }),
                    draft.original?.lessonID != lesson
                {
                    throw ContentError("关联课次", "这节课已经移除，请重新选择。")
                }
            }
            notice = nil
            session.saveLearning(next, title: "保存课堂资料", from: base, in: store, adding: draft.files) {
                session.classroom.sheet = nil
                session.classroom.select(.document(first.id))
                session.classroom.clearFeedback()
            }
        } catch { notice = error.localizedDescription }
    }
}

private struct ClassroomDocumentEditor: View {
    let session: Session
    @Binding var document: ClassroomDocument
    @Environment(StudyFormFocus.self) private var input
    @State private var passageID: UUID?
    @State private var tags = ""
    @State private var insertion = NativeEditorSelection()

    private var passage: Int? {
        document.passages.firstIndex { $0.id == passageID } ?? document.passages.indices.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("标题", text: $document.title).accessibilityIdentifier("classroom.title")
            HStack {
                Picker(
                    "关联课次",
                    selection: Binding(
                        get: { document.lessonID },
                        set: { value in
                            if document.lessonID != value { document.sourceBlockID = nil }
                            document.lessonID = value
                            document.courseID = session.catalog?.lessons.first(where: { $0.id == value })?.course.id
                        })
                ) {
                    Text("不关联").tag(nil as UUID?)
                    ForEach(session.catalog?.lessons ?? []) { lesson in
                        Text(lesson.course.title + " › " + lesson.title).tag(Optional(lesson.id))
                    }
                    if let id = document.lessonID, session.catalog?.identities[id] == nil {
                        Text("已移除的课次").tag(Optional(id))
                    }
                }.frame(maxWidth: 340)
                TextField("主题，用逗号分隔", text: $tags)
            }
            if let index = passage {
                HSplitView {
                    if document.passages.count > 1 {
                        List(selection: $passageID) {
                            ForEach(document.passages) { item in
                                VStack(alignment: .leading, spacing: 3) {
                                    if !item.location.isEmpty { Text(item.location).font(.caption).lineLimit(1) }
                                    Text(String(item.text.prefix(75))).lineLimit(2)
                                }.tag(item.id)
                            }
                        }.listStyle(.inset).frame(minWidth: 110, idealWidth: 155, maxWidth: 220).disabled(
                            input.composing)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("第 \(index + 1) 段，共 \(document.passages.count) 段")
                                .foregroundStyle(.secondary).font(.callout)
                            Spacer()
                            FormulaInsertButton(insert: { insertion.insert($0) }).disabled(input.composing)
                        }
                        NativeEditor(
                            text: $document.passages[index].text, label: "课堂内容",
                            composing: { input.composing = $0 },
                            insertion: insertion
                        ).id(document.passages[index].id)
                    }.frame(minWidth: 260)
                }
            } else {
                ContentUnavailableView(
                    "录音尚未转录", systemImage: "waveform",
                    description: Text("保存原件后，可从资料详情使用本机语音识别。"))
            }
        }
        .onAppear {
            passageID = document.passages.first?.id
            tags = document.tags.joined(separator: "，")
        }
        .onChange(of: tags) { _, new in
            document.tags = new.split(whereSeparator: { $0 == "," || $0 == "，" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
    }
}

struct ClassroomSpeechOptions: View {
    let session: Session
    let document: ClassroomDocument
    @State private var localeID = "zh-CN"
    @State private var download = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("本机转录").font(.title2.bold())
            Text(document.title).lineLimit(2)
            Picker("语音语言", selection: $localeID) {
                Text("普通话").tag("zh-CN")
                Text("英语（美国）").tag("en-US")
                Text("英语（英国）").tag("en-GB")
                Text("英语（澳大利亚）").tag("en-AU")
                Text("法语").tag("fr-FR")
                Text("日语").tag("ja-JP")
            }
            Toggle("缺少识别资源时，允许从 Apple 下载", isOn: $download)
            Text("语音在本机处理。可用语言取决于系统与已安装的资源。转录后先核对文字，保存时会替换这份资料的现有段落，录音原件不变。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { session.classroom.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("开始转录") {
                    session.classroom.transcribe(document, locale: localeID, install: download, session: session)
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 465)
    }
}
