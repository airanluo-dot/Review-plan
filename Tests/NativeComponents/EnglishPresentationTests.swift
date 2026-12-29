import AVFoundation
import AppKit
import Foundation
import StudyStore
import SwiftUI
import Testing

@testable import ReviewPlanPresentation

extension NativeSyncTests {
    @Test func englishWorkspaceRoutesWordAndKeepsAttemptsPrivate() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        let lesson = try await host.seed()
        let block = try #require(lesson.blocks.first)
        let session = host.session
        let source = EnglishSource(courseID: lesson.course.id, lessonID: lesson.id, blockID: block.id)
        let candidate = try #require(
            EnglishExtractor.extract(
                from: "I commute by tram.", source: source
            ).first { $0.word.key == "commute" })
        session.updateLearning(
            "添加合成词条",
            {
                try $0.english.importWords([candidate.word])
            })
        try await host.waitFor { session.operation == nil }
        let item = try #require(session.learning.english.words.first)
        session.showStudy(.english, target: item.id)
        let navigation = EnglishNavigation()
        navigation.reveal(item.id, in: session.learning.english)
        #expect(navigation.wordID == item.id && navigation.page == .words)
        let projection = try EnglishProjection(
            record: session.learning.english, personal: session.personal, today: .now, calendar: .current)
        _ = try await host.render(
            EnglishWordDetail(
                session: session, navigation: navigation, word: item, projection: projection,
                edit: {}, archive: {}, practiseAll: {}),
            width: 460, height: 530, title: "english-term")
        let visible = try await host.text("english-term")
        #expect(visible.localizedCaseInsensitiveContains("commute"))
        _ = try await host.render(
            EnglishWorkspace(session: session), width: 660, height: 470, dark: true, title: "english-workspace-dark"
        )
        let question = try #require(EnglishDrill.make(.dictation, words: [item]).first)
        let attempt = try question.score(response: item.term, elapsed: 3)
        session.updateLearning("保存合成练习", { try $0.english.record(attempt, for: item) })
        try await host.waitFor { session.operation == nil }
        let second = try await host.companionWindow()
        #expect(second.learning.english.attempts == [attempt])
        #expect(second.personal.reviewEvents.isEmpty)
        #expect(try await host.library.cloudSummary().pending.isEmpty)
        session.openStudySource(block.id)
        #expect(session.studyArea == nil && session.blockID == block.id)
    }

    @Test func englishDraftProtectsHalfComposedInputInThisWindowOnly() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await host.refresh()
        let session = host.session
        let companion = try await host.companionWindow()
        var draft = ""
        let input = Binding(get: { draft }, set: { draft = $0 })
        let form = EnglishForm(session: session, title: "输入测试", dirty: false, save: {}) {
            EnglishEditor(text: input, label: "合成文本")
        }
        let surface = try await host.render(form, width: 560, height: 440, title: "english-draft")
        let field = try #require(
            host.nativeViews(NSTextView.self, in: surface).first {
                $0.accessibilityIdentifier() == "native-editor"
            })
        field.setMarkedText(
            "pin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: 0, length: 0))
        try await host.waitFor { !session.englishEdits.isEmpty }
        #expect(draft.isEmpty && field.hasMarkedText())
        #expect(session.needsCloseProtection && !companion.needsCloseProtection)
        #expect(await session.flush() == false)
        field.insertText("拼", replacementRange: field.markedRange())
        field.unmarkText()
        try await host.waitFor { session.englishEdits.isEmpty }
        #expect(draft == "拼")
    }

    @Test func englishWaveformReadsOnlyLocalFramesAndSharesTheClassroomOriginal() async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        try await host.refresh()
        let session = host.session
        let url = host.root.appendingPathComponent("synthetic.caf")
        try Self.writeSyntheticPeaks(url)
        let duration = try EnglishSound.duration(url)
        let peaks = try EnglishSound.waveform(url)
        #expect(abs(duration - 1) < 0.001)
        #expect(!peaks.isEmpty && peaks.count <= 2_048)
        #expect(peaks.max() == 0.75 && peaks.first == 0 && peaks.last == 0)
        let player = try EnglishPlayback(url: url)
        player.select(0.25, 0.75)
        player.seek(0.5)
        let ticket = player.ticket
        player.stop()
        #expect(!player.playing && player.ticket != ticket)
        #expect(player.lower == 0.25 && player.upper == 0.75 && player.time == 0.5)
        let other = try #require(URL(string: "file://other.invalid/audio.caf"))
        #expect(throws: (any Error).self) { try EnglishSound.open(other) }
        session.importLearningMedia(
            from: url, title: "导入合成录音",
            update: { media, records in
                let transcript = [
                    StudyPassage(text: "First", start: 0.1, end: 0.5),
                    StudyPassage(text: "Second", start: 0.5, end: 0.9),
                ]
                records.classroom.documents.append(
                    .init(title: "合成课堂", kind: .audio, passages: transcript, mediaID: media.id))
            })
        try await host.waitFor { session.operation == nil }
        let document = try #require(session.learning.classroom.documents.first)
        session.listenInEnglish(document)
        try await host.waitFor { session.operation == nil }
        let track = try #require(session.learning.english.tracks.first)
        #expect(track.mediaID == document.mediaID)
        #expect(track.cues.map(\.text) == ["First", "Second"])
        #expect(session.studyArea == .english && session.studyTarget == track.id)
        session.listenInEnglish(document)
        #expect(session.learning.english.tracks.count == 1 && session.learning.media.count == 1)
        var removed = session.learning
        removed.english.tracks.removeAll()
        removed.removeUnreferencedMedia()
        #expect(removed.media.map(\.id) == [track.mediaID])
    }

    /// Silent PCM with two isolated impulses. No playback or microphone access.
    private static func writeSyntheticPeaks(_ destination: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2))
        let file = try AVAudioFile(forWriting: destination, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            for frame in 0..<16_000 { channels[channel][frame] = 0 }
        }
        channels[0][3_000] = 0.5
        channels[1][12_000] = -0.75
        try file.write(from: buffer)
        file.close()
    }
}
