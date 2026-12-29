import AppKit
import Observation
import StudyCore
import StudyStore
import SwiftUI

@MainActor @Observable
final class EnglishNavigation {
    enum Section: String, CaseIterable {
        case words = "词库", practice = "练习", audio = "精听与跟读", reading = "阅读", writing = "写作", trends = "趋势"
    }

    var page = Section.words
    var wordID: UUID?
    var passageID: UUID?
    var paragraphID: UUID?
    var trackID: UUID?
    var cueID: UUID?
    var essayID: UUID?
    var practiceSelection: Set<UUID>?
    var filter = EnglishWordFilter()
    let voice = EnglishVoice()

    func openWord(_ word: EnglishWord) {
        filter = EnglishWordFilter()
        filter.archived = word.archived
        wordID = word.id
        page = .words
    }

    func practise(_ words: [EnglishWord]?) {
        practiceSelection = words.map { Set($0.map(\.id)) }
        page = .practice
    }

    func reveal(_ target: UUID, in record: EnglishRecord) {
        if let word = record.words.first(where: { $0.id == target }) {
            openWord(word)
        } else if record.essays.contains(where: { $0.id == target }) {
            essayID = target
            page = .writing
        } else if let passage = record.passages.first(where: {
            $0.id == target || $0.paragraphs.contains(where: { $0.id == target })
        }) {
            passageID = passage.id
            paragraphID = target == passage.id ? nil : target
            page = .reading
        } else if let track = record.tracks.first(where: {
            $0.id == target || $0.cues.contains(where: { $0.id == target })
        }) {
            trackID = track.id
            cueID = target == track.id ? nil : target
            page = .audio
        }
    }
}

struct EnglishRefresh: Equatable {
    let revision: UUID?
    let generation: UUID?
    let events: Int
    let today: Date

    @MainActor init(_ session: Session, today: Date) {
        revision = session.learningRevision
        generation = session.snapshot?.generation
        events = session.personal.reviewEvents.count
        self.today = today
    }
}

struct EnglishProjection: Sendable {
    let id = UUID()
    let memory: [UUID: ReviewMemory]
    let network: EnglishNetwork
    let byID: [UUID: EnglishWord]
    let due: [UUID]

    private let words: [EnglishWord]
    private let attempts: [EnglishAttempt]
    private let events: [UUID: VaultReviewEvent]

    init(
        record: EnglishRecord, personal: Personal, today: Date,
        calendar: Calendar, cached: Self? = nil
    ) throws {
        words = record.words
        attempts = record.attempts
        events = personal.reviewEvents
        if let cached, cached.words == words {
            // An answer changes scheduling but not the vocabulary network.
            network = cached.network
            byID = cached.byID
            if cached.attempts == attempts, cached.events == events {
                memory = cached.memory
            } else {
                memory = try record.memory(personal: personal)
            }
        } else {
            network = try EnglishNetwork(words: words)
            byID = Dictionary(words.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            memory = try record.memory(personal: personal)
        }
        let schedules = memory
        let tomorrow = calendar.dateInterval(of: .day, for: today)?.end ?? today
        due = record.words.compactMap { word -> (UUID, Date)? in
            guard !word.archived, let next = schedules[word.id]?.due, next < tomorrow else { return nil }
            return (word.id, next)
        }.sorted { $0.1 == $1.1 ? $0.0.uuidString < $1.0.uuidString : $0.1 < $1.1 }.map(\.0)
    }
}

struct EnglishWorkspace: View {
    let session: Session
    @State private var navigation = EnglishNavigation()
    @State private var projection: EnglishProjection?
    @State private var error: String?
    @State private var today = Date()
    @State private var voiceSettings = false
    @State private var source: EnglishInput?

    var body: some View {
        @Bindable var navigation = navigation
        let refresh = EnglishRefresh(session, today: today)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("英语学习", selection: $navigation.page) {
                    ForEach(EnglishNavigation.Section.allCases, id: \.self) { section in
                        Text(section.rawValue).tag(section)
                            .accessibilityIdentifier("english.page." + section.rawValue)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                if navigation.page != .audio {
                    Button("朗读设置", systemImage: "speaker.wave.2") { voiceSettings.toggle() }
                        .help("选择英语声音和语速")
                        .accessibilityIdentifier("english.voice")
                        .popover(isPresented: $voiceSettings) { EnglishVoiceSettings(voice: navigation.voice) }
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if let error {
                ContentUnavailableView {
                    Label("无法读取英语记录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { today = .now }
                }
            } else if let projection {
                content(projection)
            } else {
                ProgressView("正在整理词汇…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: refresh) {
            error = nil
            let record = session.learning.english, personal = session.personal, calendar = Calendar.current
            let previous = projection
            let worker = Task.detached(priority: .userInitiated) {
                try EnglishProjection(
                    record: record, personal: personal, today: refresh.today, calendar: calendar, cached: previous)
            }
            let value = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            switch value {
            case .success(let result): projection = result
            case .failure(let issue): error = issue.localizedDescription
            }
        }
        .onAppear { navigation.voice.refresh() }
        .onChange(of: session.studyTarget, initial: true) { _, target in
            guard let target else { return }
            session.studyTarget = nil
            if session.learning.classroom.documents.contains(where: { $0.id == target }) {
                source = .document(target)
            } else if session.catalog?.roles[target] == "block" {
                source = .block(target)
            } else {
                navigation.reveal(target, in: session.learning.english)
            }
        }
        .sheet(item: $source) { item in
            EnglishExtractionSheet(session: session, initial: item) { ids in
                if let id = ids.first { navigation.reveal(id, in: session.learning.english) }
            }
        }
        .onChange(of: navigation.page) { _, _ in navigation.voice.stop() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in today = .now }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            navigation.voice.stop()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            today = .now
        }
        .onDisappear { navigation.voice.stop() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("english.workspace")
    }

    @ViewBuilder private func content(_ projection: EnglishProjection) -> some View {
        switch navigation.page {
        case .words:
            EnglishWordList(session: session, navigation: navigation, projection: projection)
        case .practice:
            EnglishTraining(session: session, navigation: navigation, projection: projection)
        case .audio:
            EnglishListening(session: session, navigation: navigation)
        case .reading:
            EnglishReading(session: session, navigation: navigation)
        case .writing:
            EnglishWriting(session: session, navigation: navigation)
        case .trends:
            EnglishTrends(session: session, navigation: navigation, projection: projection)
        }
    }
}

/// A sheet owns its form until the journal confirms the write. Do not dismiss
/// drafts on a failed save, a stale-version conflict or a cancelled operation.
struct EnglishForm<Content: View>: View {
    let session: Session
    let title: String
    var submit = "保存"
    var dirty = true
    var enabled = true
    var width: CGFloat = 530
    var height: CGFloat = 420
    let save: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @State private var discard = false
    @State private var draftID = UUID()
    @State private var input = EnglishDraftFocus()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
            }.padding(16)
            Divider()
            content().environment(input).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            if let message = session.error {
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
            }
            HStack {
                if session.busy != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") {
                    guard !input.hasMarkedText else { return }
                    if dirty { discard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button(submit) {
                    guard input.finishEditing() else { return }
                    save()
                }
                .keyboardShortcut(.defaultAction).disabled(!enabled || input.composing)
                .accessibilityIdentifier("english.form.save")
            }.padding(16)
        }
        .frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        .background(EnglishFormHost(focus: input).frame(width: 0, height: 0))
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) {
            input.observe($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) {
            input.observe($0)
        }
        .interactiveDismissDisabled(dirty || input.composing || session.busy != nil)
        .onAppear { input.attach(session) }
        .onChange(of: dirty, initial: true) { _, changed in
            if changed { session.englishEdits.insert(draftID) } else { session.englishEdits.remove(draftID) }
        }
        // Successful save, explicit discard and window teardown all converge
        // here. A failed asynchronous write leaves the guard in place.
        .onDisappear {
            input.detach()
            session.englishEdits.remove(draftID)
        }
        .disabled(session.busy != nil)
        .confirmationDialog("放弃尚未保存的更改？", isPresented: $discard) {
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
    }
}
