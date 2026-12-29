import AppKit
import Foundation
import StudyCore
import StudyStore
import SwiftUI
import UniformTypeIdentifiers

extension Session {
    /// Use the same private original for classroom transcription and listening.
    /// Never duplicate the recording or send it to a speech service.
    func listenInEnglish(_ document: ClassroomDocument) {
        guard let mediaID = document.mediaID, let store = library, let base = snapshot,
            base.learning.media.contains(where: { $0.id == mediaID && $0.isAudio }),
            base.learning.classroom.documents.contains(document)
        else { error = "这份录音已移动或无法读取，请重新选择。"; return }
        if let existing = base.learning.english.tracks.first(where: { $0.mediaID == mediaID }) {
            showStudy(.english, target: existing.id)
            return
        }
        perform("准备英语精听") {
            let url = try await store.learningMediaURL(mediaID, from: base)
            let prepared = try await Task.detached(priority: .userInitiated) {
                let duration = try EnglishSound.duration(url)
                var track = EnglishTrack(mediaID: mediaID, title: document.title, duration: duration)
                track.documentID = document.id
                let timed = document.passages.filter { $0.start != nil }.sorted {
                    ($0.start ?? 0) < ($1.start ?? 0)
                }
                for (index, passage) in timed.enumerated() {
                    try Task.checkCancellation()
                    guard let start = passage.start else { continue }
                    let next = index + 1 < timed.count ? timed[index + 1].start : nil
                    let end = min(duration, passage.end ?? next ?? duration)
                    let cue = EnglishCue(start: start, end: end, text: passage.text)
                    guard (try? cue.check(duration: duration)) != nil else { continue }
                    track.cues.append(cue)
                }
                return track
            }.value
            try Task.checkCancellation()
            var records = base.learning
            records.english.tracks.append(prepared)
            let saved = try await store.saveLearning(records, from: base, title: "添加课堂录音到精听")
            self.acceptLearning(saved)
            self.showStudy(.english, target: prepared.id)
        }
    }
}

struct EnglishListening: View {
    let session: Session
    @Bindable var navigation: EnglishNavigation
    @State private var choosing = false
    @State private var deleting: EnglishTrack?

    private var tracks: [EnglishTrack] { session.learning.english.tracks }
    private var selected: EnglishTrack? { tracks.first { $0.id == navigation.trackID } }

    private var recordings: [ClassroomDocument] {
        let audio = Set(session.learning.media.filter(\.isAudio).map(\.id))
        return session.learning.classroom.documents.filter { $0.mediaID.map(audio.contains) ?? false }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(tracks.reversed(), selection: $navigation.trackID) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).lineLimit(2).fontWeight(.medium)
                        Text(EnglishSound.description(item.duration) + " · \(item.cues.count) 句")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4).tag(item.id)
                    .contextMenu {
                        if let id = item.documentID {
                            Button("原课堂资料") { session.showStudy(.classroom, target: id) }
                        }
                        Button("删除音轨…", role: .destructive) { deleting = item }
                    }
                }.listStyle(.inset)
                Divider()
                Menu("添加音频", systemImage: "plus") {
                    Button("选择本机录音…") { choosing = true }
                    if !recordings.isEmpty {
                        Section("课堂资料") {
                            ForEach(recordings) { item in
                                Button(item.title) { session.listenInEnglish(item) }
                            }
                        }
                    }
                }.padding(10).accessibilityIdentifier("english.audio.add")
            }.frame(minWidth: 160, idealWidth: 205, maxWidth: 285)
            Group {
                if let selected {
                    EnglishListeningDesk(session: session, navigation: navigation, track: selected) {
                        deleting = selected
                    }.id(selected.id)
                } else {
                    ContentUnavailableView {
                        Label("精听与跟读", systemImage: "waveform")
                    } description: {
                        Text("加入本机音频或已有课堂录音，选择片段精听。可逐句跟读、回放并与原音对比。")
                    } actions: {
                        Button("选择音频…") { choosing = true }.buttonStyle(.glassProminent)
                    }
                }
            }.frame(minWidth: 385, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: tracks.map(\.id), initial: true) { _, ids in
            if selected == nil { navigation.trackID = ids.last }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audio, .mpeg4Movie]) { selected in
            do { try load(selected.get()) } catch { session.error = error.localizedDescription }
        }
        .confirmationDialog(
            "删除音轨、精听片段及跟读录音？其他课堂资料不会删除。",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { item in
            Button("删除音轨", role: .destructive) {
                session.updateLearning(
                    "删除精听录音",
                    { records in
                        guard records.english.tracks.contains(item) else { throw EnglishRecord.stale }
                        records.english.tracks.removeAll { $0.id == item.id }
                        records.removeUnreferencedMedia()
                    })
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func load(_ url: URL) throws {
        guard let store = session.library, let base = session.snapshot,
            LearningMedia.audioTypes.contains(url.pathExtension.lowercased())
        else { throw ContentError("精听", "请选择本机可播放的 M4A、MP3、AAC、WAV、CAF、AIFF 或 FLAC 文件。") }
        session.perform("导入精听音频") {
            let job = Task.detached(priority: .userInitiated) {
                let file = try LearningMediaImport.prepare(url)
                let duration = try EnglishSound.duration(url)
                try file.verifySource()
                let track = EnglishTrack(
                    mediaID: file.media.id, title: url.deletingPathExtension().lastPathComponent, duration: duration
                )
                return (file, track)
            }
            let (file, track) = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            try Task.checkCancellation()
            var records = base.learning
            records.media.append(file.media)
            records.english.tracks.append(track)
            let saved = try await store.saveLearning(records, from: base, title: "导入精听音频", adding: [file])
            session.acceptLearning(saved)
            navigation.trackID = track.id
        }
    }
}

private struct EnglishListeningDesk: View {
    let session: Session
    let navigation: EnglishNavigation
    let track: EnglishTrack
    let delete: () -> Void
    @State private var playback: EnglishPlayback?
    @State private var waveform = [Float]()
    @State private var waveformIssue = false
    @State private var loadingError: String?
    @State private var selectedCue: UUID?
    @State private var cueDraft: EnglishCue?
    @State private var importing = false
    @State private var extracting = false
    @State private var recording = false
    @State private var showingTakes = false
    @State private var showingText = true
    @State private var reload = UUID()
    @State private var deletingCue: EnglishCue?
    @State private var deletingTake: EnglishTake?
    @State private var editingTake: EnglishTake?

    private var index: Int? { track.cues.firstIndex { $0.id == selectedCue } }

    var body: some View {
        Group {
            if let playback {
                content(playback)
            } else if let loadingError {
                ContentUnavailableView {
                    Label("无法读取录音", systemImage: "speaker.slash")
                } description: {
                    Text(loadingError)
                } actions: {
                    Button("重新读取") { reload = UUID() }
                }
            } else {
                ProgressView("正在核对音频…")
            }
        }
        .task(id: reload) { await load() }
        .onChange(of: navigation.cueID) { _, _ in selectRequestedCue() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            playback?.stop()
        }
        .onDisappear { playback?.stop() }
        .sheet(item: $cueDraft) { draft in
            EnglishCueEditor(session: session, track: track, value: draft) { cue in
                selectedCue = cue.id
                playback?.select(cue.start, cue.end)
            }
        }
        .sheet(isPresented: $importing) { EnglishCaptionEditor(session: session, track: track) }
        .sheet(isPresented: $extracting) {
            EnglishExtractionSheet(session: session, initial: .audio(track.id)) { _ in }
        }
        .sheet(isPresented: $recording) {
            if let playback {
                EnglishRecording(session: session, track: track, player: playback) { showingTakes = true }
            }
        }
        .sheet(item: $editingTake) { take in EnglishTakeNote(session: session, track: track, take: take) }
        .confirmationDialog(
            "从精听中移除此句？原始音频不会改变。",
            isPresented: Binding(get: { deletingCue != nil }, set: { if !$0 { deletingCue = nil } }),
            presenting: deletingCue
        ) { cue in
            Button("移除句子", role: .destructive) { remove(cue) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "删除这段跟读录音及笔记？",
            isPresented: Binding(get: { deletingTake != nil }, set: { if !$0 { deletingTake = nil } }),
            presenting: deletingTake
        ) { take in
            Button("删除录音", role: .destructive) { remove(take) }
            Button("取消", role: .cancel) {}
        }
    }

    private func content(_ player: EnglishPlayback) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(track.title).font(.headline).lineLimit(1)
                Spacer()
                Button("跟读录音…", systemImage: "mic") {
                    player.stop()
                    recording = true
                }
                .accessibilityIdentifier("english.audio.record")
                Menu {
                    Button("导入逐句时间…") {
                        player.stop(); importing = true
                    }
                    Button("提取单词与短语…") {
                        player.stop(); extracting = true
                    }.disabled(track.cues.isEmpty)
                    if let id = track.documentID { Button("打开课堂资料") { session.showStudy(.classroom, target: id) } }
                    Divider()
                    Button("删除音轨…", role: .destructive, action: delete)
                } label: {
                    Label("音轨操作", systemImage: "ellipsis.circle")
                }.labelStyle(.iconOnly).fixedSize()
            }
            EnglishTransport(player: player, peaks: waveform, waveformIssue: waveformIssue)
            if let message = player.issue {
                Text(message).foregroundStyle(.red).font(.callout).lineLimit(3)
            }
            Divider()
            HStack {
                Picker("精听列表", selection: $showingTakes) {
                    Text("逐句").tag(false)
                    Text("跟读 \(track.takes.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if !showingTakes {
                    Toggle("显示文本", isOn: $showingText)
                    Button("保存片段…") {
                        player.stop()
                        cueDraft = EnglishCue(start: player.lower, end: player.upper)
                    }
                }
            }
            if showingTakes { takes(player) } else { sentences(player) }
        }
        .padding(14)
        .task(id: player.ticket) {
            while !Task.isCancelled && player.playing {
                player.inspect()
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            }
        }
    }

    @ViewBuilder private func sentences(_ player: EnglishPlayback) -> some View {
        if track.cues.isEmpty {
            VStack(spacing: 8) {
                Text("拖动波形定位，标记 A、B 后保存片段，或从带时间的转录生成分句。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("导入逐句时间…") {
                    player.stop(); importing = true
                }
                .accessibilityIdentifier("english.audio.captions")
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack {
                Button("上一句", systemImage: "backward.end.fill") { move(-1, player) }
                    .disabled((index ?? 0) <= 0)
                Button("下一句", systemImage: "forward.end.fill") { move(1, player) }
                    .disabled((index ?? -1) >= track.cues.count - 1)
                Spacer()
                Button("导入逐句时间…") {
                    player.stop(); importing = true
                }.buttonStyle(.link)
            }
            ScrollViewReader { proxy in
                List(track.cues, selection: $selectedCue) { item in
                    HStack {
                        Button("播放此句", systemImage: "play.circle") { play(item, player) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                        Text(EnglishSound.description(item.start)).font(.caption).monospacedDigit()
                        if showingText {
                            Text(item.text.isEmpty ? "未填写文本" : item.text).lineLimit(3)
                        } else {
                            Text("已隐藏").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("编辑片段…", systemImage: "pencil") {
                            player.stop(); cueDraft = item
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }.padding(.vertical, 3).id(item.id).tag(item.id)
                        .contextMenu {
                            Button("播放此句") { play(item, player) }
                            Button("编辑片段…") {
                                player.stop(); cueDraft = item
                            }
                            Button("移除句子…", role: .destructive) { deletingCue = item }
                        }
                }.listStyle(.inset)
                    .onChange(of: selectedCue, initial: true) { _, id in
                        guard let id, let item = track.cues.first(where: { $0.id == id }) else { return }
                        if player.lower != item.start || player.upper != item.end {
                            player.select(item.start, item.end)
                        }
                        proxy.scrollTo(id)
                    }
            }
        }
    }

    @ViewBuilder private func takes(_ player: EnglishPlayback) -> some View {
        if track.takes.isEmpty {
            Text("选择片段后点“跟读录音”，完成后可依次播放原音和自己的录音。")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(track.takes.reversed()) { take in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(take.date, format: .dateTime.month().day().hour().minute())
                        Text(EnglishSound.description(take.duration)).monospacedDigit()
                        Spacer()
                        Button("回放") { play(take, player, compare: false) }
                        Button("原音对比") { play(take, player, compare: true) }
                        Menu {
                            Button("跟读笔记…") { editingTake = take }
                            Button("删除录音…", role: .destructive) { deletingTake = take }
                        } label: {
                            Label("录音操作", systemImage: "ellipsis.circle")
                        }.labelStyle(.iconOnly).fixedSize()
                    }
                    Text(
                        "原音 " + EnglishSound.description(take.sourceStart) + " – "
                            + EnglishSound.description(take.sourceEnd)
                    ).font(.caption).foregroundStyle(.secondary)
                    if !take.note.isEmpty { Text(take.note).lineLimit(4).textSelection(.enabled) }
                }.padding(.vertical, 3)
            }.listStyle(.inset)
        }
    }

    private func load() async {
        loadingError = nil
        do {
            let url = try await session.learningMediaURL(track.mediaID)
            try Task.checkCancellation()
            playback = try EnglishPlayback(url: url)
            selectRequestedCue()
            let worker = Task.detached(priority: .utility) { try EnglishSound.waveform(url) }
            let outcome = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            switch outcome {
            case .success(let peaks): waveform = peaks
            case .failure: waveformIssue = true
            }
        } catch {
            if !Task.isCancelled { loadingError = error.localizedDescription }
        }
    }

    private func selectRequestedCue() {
        guard playback != nil, let id = navigation.cueID, track.cues.contains(where: { $0.id == id }) else {
            return
        }
        selectedCue = id
        navigation.cueID = nil
    }

    private func move(_ offset: Int, _ player: EnglishPlayback) {
        let next = (index ?? -1) + offset
        guard track.cues.indices.contains(next) else { return }
        play(track.cues[next], player)
    }

    private func play(_ cue: EnglishCue, _ player: EnglishPlayback) {
        selectedCue = cue.id
        player.select(cue.start, cue.end)
        player.start()
    }

    private func play(_ take: EnglishTake, _ player: EnglishPlayback, compare: Bool) {
        player.stop()
        let current = player.ticket
        Task {
            do {
                let url = try await session.learningMediaURL(take.mediaID)
                guard current == player.ticket else { return }
                if compare {
                    selectedCue = nil
                    player.select(take.sourceStart, take.sourceEnd)
                    player.start(followedBy: url)
                } else {
                    try player.playTake(url)
                }
            } catch { player.issue = error.localizedDescription }
        }
    }

    private func remove(_ cue: EnglishCue) {
        session.updateLearning(
            "移除精听句子",
            { records in
                guard let i = records.english.tracks.firstIndex(where: { $0.id == track.id }),
                    let j = records.english.tracks[i].cues.firstIndex(of: cue)
                else { throw EnglishRecord.stale }
                records.english.tracks[i].cues.remove(at: j)
            })
    }

    private func remove(_ take: EnglishTake) {
        playback?.stop()
        session.updateLearning(
            "删除跟读录音",
            { records in
                guard let i = records.english.tracks.firstIndex(where: { $0.id == track.id }),
                    let j = records.english.tracks[i].takes.firstIndex(of: take)
                else { throw EnglishRecord.stale }
                records.english.tracks[i].takes.remove(at: j)
                records.removeUnreferencedMedia()
            })
    }
}
