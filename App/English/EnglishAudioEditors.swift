import Foundation
import StudyCore
import StudyStore
import SwiftUI
import UniformTypeIdentifiers

struct EnglishCueEditor: View {
    let session: Session
    let track: EnglishTrack
    let saved: (EnglishCue) -> Void
    private let prior: EnglishCue?
    @State private var cue: EnglishCue
    @Environment(\.dismiss) private var dismiss

    init(session: Session, track: EnglishTrack, value: EnglishCue, saved: @escaping (EnglishCue) -> Void) {
        self.session = session
        self.track = track
        self.saved = saved
        self.prior = track.cues.first { $0.id == value.id }
        _cue = State(initialValue: value)
    }

    var body: some View {
        EnglishForm(
            session: session, title: prior == nil ? "保存精听片段" : "编辑精听片段", dirty: prior != cue, save: save
        ) {
            Form {
                Section("片段时间 · 秒") {
                    TextField("起点 A", value: $cue.start, format: .number.precision(.fractionLength(0...3)))
                    TextField("终点 B", value: $cue.end, format: .number.precision(.fractionLength(0...3)))
                    Text("总时长  " + EnglishSound.description(track.duration)).foregroundStyle(.secondary)
                }
                Section("逐句文本（可选）") {
                    TextEditor(text: $cue.text).frame(minHeight: 90).accessibilityLabel("逐句文本")
                }
            }.formStyle(.grouped)
        }
    }

    private func save() {
        session.updateLearning("保存精听片段", { records in
            guard let i = records.english.tracks.firstIndex(where: { $0.id == track.id }),
                records.english.tracks[i].cues.first(where: { $0.id == cue.id }) == prior
            else { throw EnglishRecord.stale }
            try records.english.tracks[i].save(cue)
        }, onSaved: {
            saved(cue)
            dismiss()
        })
    }
}

struct EnglishCaptionEditor: View {
    let session: Session
    let track: EnglishTrack
    @State private var choosing = false
    @State private var text = ""
    @State private var issue: String?
    @State private var preview = [EnglishCue]()
    @State private var loading = false
    @State private var request: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        EnglishForm(
            session: session, title: "导入逐句时间", submit: "追加 \(preview.count) 句",
            dirty: !text.isEmpty, enabled: !preview.isEmpty && !loading, width: 540, height: 460, save: save
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("选择字幕文件…") { choosing = true }
                    Spacer()
                    Button("检查时间与预览") { request = UUID() }.disabled(text.isEmpty || loading)
                }
                Text("粘贴 SRT、VTT，或每行以 [00:12] 等时间开头的转录。已有分句会保留。")
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $text).accessibilityLabel("带时间转录")
                    .onChange(of: text) { _, _ in
                        request = nil
                        loading = false
                        preview = []
                        issue = nil
                    }
                if loading { ProgressView("正在核对…") }
                if let issue { Text(issue).foregroundStyle(.secondary) }
                if !preview.isEmpty {
                    Text("将追加 \(preview.count) 句 · 前三句").font(.headline)
                    ForEach(preview.prefix(3)) { row in
                        HStack {
                            Text(EnglishSound.description(row.start)).monospacedDigit().font(.caption)
                            Text(row.text).lineLimit(1)
                        }
                    }
                }
            }.padding(16)
        }
        .task(id: request) {
            guard let request else { return }
            await check(request)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: allowedTypes) { result in
            do {
                let url = try result.get()
                Task {
                    do { text = try await Task.detached { try Self.read(url) }.value }
                    catch { issue = error.localizedDescription }
                }
            } catch { issue = error.localizedDescription }
        }
    }

    private var allowedTypes: [UTType] {
        [.plainText] + ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) }
    }

    nonisolated private static func read(_ url: URL) throws -> String {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw ContentError("字幕", "请选择这台 Mac 上的字幕文件。")
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let facts = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.isFileURL, facts.isRegularFile == true, facts.isSymbolicLink != true,
            let size = facts.fileSize, (1...(8 << 20)).contains(size)
        else { throw ContentError("字幕", "请选择不超过 8 MiB 的普通字幕文件。") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: size + 1), bytes.count == size,
            let source = String(data: bytes, encoding: .utf8)
        else { throw ContentError("字幕", "文件不完整或并非 UTF-8 文本。") }
        return source
    }

    private struct Fingerprint: Hashable {
        let start: Double
        let end: Double
        let text: String
        init(_ cue: EnglishCue) { start = cue.start; end = cue.end; text = cue.text }
    }

    private func check(_ id: UUID) async {
        issue = nil
        loading = true
        let value = text, item = track
        let job = Task.detached(priority: .userInitiated) {
            let rows = try EnglishTimedText.parse(value, duration: item.duration)
            var known = Set(item.cues.map(Fingerprint.init))
            return rows.filter { known.insert(Fingerprint($0)).inserted }
        }
        let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
        guard !Task.isCancelled, request == id else { return }
        loading = false
        switch result {
        case .success(let cues):
            preview = cues
            if preview.isEmpty { issue = "这些句子已在现有列表中。" }
        case .failure(let error): issue = error.localizedDescription
        }
    }

    private func save() {
        session.updateLearning("导入逐句时间", { records in
            guard let index = records.english.tracks.firstIndex(of: track) else { throw EnglishRecord.stale }
            records.english.tracks[index].cues += preview
            records.english.tracks[index].cues.sort { $0.start < $1.start }
        }, onSaved: { dismiss() })
    }
}

struct EnglishTakeNote: View {
    let session: Session
    let track: EnglishTrack
    let take: EnglishTake
    @State private var note: String
    @Environment(\.dismiss) private var dismiss

    init(session: Session, track: EnglishTrack, take: EnglishTake) {
        self.session = session
        self.track = track
        self.take = take
        _note = State(initialValue: take.note)
    }

    var body: some View {
        EnglishForm(session: session, title: "跟读笔记", dirty: note != take.note, height: 290, save: save) {
            TextEditor(text: $note).accessibilityLabel("跟读笔记").padding(16)
        }
    }

    private func save() {
        session.updateLearning("保存跟读笔记", { records in
            guard let i = records.english.tracks.firstIndex(where: { $0.id == track.id }),
                let j = records.english.tracks[i].takes.firstIndex(of: take)
            else { throw EnglishRecord.stale }
            records.english.tracks[i].takes[j].note = note
        }, onSaved: { dismiss() })
    }
}
