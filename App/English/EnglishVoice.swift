import AVFoundation
import Observation
import SwiftUI

@MainActor @Observable
final class EnglishVoice {
    @ObservationIgnored private var synth: AVSpeechSynthesizer?
    private static let speedKey = "ReviewPlan.English.speechRate"
    private static let voiceKey = "ReviewPlan.English.speechVoice"
    private(set) var voices = [AVSpeechSynthesisVoice]()
    var selected: String {
        didSet { UserDefaults.standard.set(selected, forKey: Self.voiceKey) }
    }
    var speed: Double {
        didSet { UserDefaults.standard.set(speed, forKey: Self.speedKey) }
    }
    var available: Bool { !voices.isEmpty }

    init() {
        selected = UserDefaults.standard.string(forKey: Self.voiceKey) ?? ""
        let previous = UserDefaults.standard.double(forKey: Self.speedKey)
        speed = (0.5...1.5).contains(previous) ? previous : 1
    }

    func refresh() {
        voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("en-") }
            .sorted {
                $0.language == $1.language
                    ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.language < $1.language
            }
        if !voices.contains(where: { $0.identifier == selected }) { selected = "" }
    }

    func speak(_ text: String) {
        guard available else { return }
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice =
            voices.first(where: { $0.identifier == selected })
            ?? AVSpeechSynthesisVoice(language: "en-US") ?? voices.first
        utterance.rate = min(
            AVSpeechUtteranceMaximumSpeechRate,
            max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed)))
        if synth == nil { synth = AVSpeechSynthesizer() }
        synth?.speak(utterance)
    }

    func stop() { _ = synth?.stopSpeaking(at: .immediate) }
}

struct EnglishVoiceSettings: View {
    @Bindable var voice: EnglishVoice

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("英语朗读").font(.headline)
            if voice.available {
                Picker("声音", selection: $voice.selected) {
                    Text("系统英语").tag("")
                    ForEach(voice.voices, id: \.identifier) { item in
                        Text(item.name + " · " + item.language).tag(item.identifier)
                    }
                }
                HStack {
                    Slider(value: $voice.speed, in: 0.5...1.5, step: 0.05) { Text("语速") }
                    Text(voice.speed.formatted(.number.precision(.fractionLength(2))) + "×").monospacedDigit()
                }
                HStack {
                    Button("试听") { voice.speak("I review new words every morning.") }
                    Button("停止") { voice.stop() }
                }
            } else {
                Text("这台 Mac 暂无可用英语声音。请在系统设置的辅助功能中添加英语语音，随后刷新。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("刷新声音列表") { voice.refresh() }.buttonStyle(.link)
        }
        .frame(width: 305).padding(16).onAppear { voice.refresh() }
    }
}
