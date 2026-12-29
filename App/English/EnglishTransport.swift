import Foundation
import StudyStore
import SwiftUI

struct EnglishTransport: View {
    @Bindable var player: EnglishPlayback
    let peaks: [Float]
    let waveformIssue: Bool
    @State private var resume = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            waveform
            HStack {
                Button {
                    player.toggle()
                } label: {
                    Label(player.playing ? "暂停" : "播放", systemImage: player.playing ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                }
                .keyboardShortcut(.space, modifiers: [])
                .help("播放或暂停（空格）").accessibilityIdentifier("english.audio.play")
                Slider(
                    value: Binding(get: { player.time }, set: player.seek), in: 0...player.duration,
                    onEditingChanged: { editing in
                        if editing {
                            resume = player.playing && !player.playingTake
                            player.stop()
                        } else if resume {
                            resume = false
                            if player.time >= player.lower && player.time < player.upper { player.start() }
                        }
                    }
                ) { Text("播放位置") }
                .labelsHidden().accessibilityValue(EnglishSound.description(player.time))
                if player.playingTake {
                    Text("跟读回放").foregroundStyle(.secondary)
                } else {
                    Text(EnglishSound.description(player.time) + " / " + EnglishSound.description(player.duration))
                        .font(.caption).monospacedDigit().fixedSize()
                }
            }
            HStack {
                Button("A  " + EnglishSound.description(player.lower)) {
                    player.select(player.time, player.time >= player.upper ? player.duration : player.upper)
                }.help("把当前位置设为片段起点")
                Button("B  " + EnglishSound.description(player.upper)) {
                    player.select(player.lower, player.time)
                }.help("把当前位置设为片段终点")
                Button("全程") { player.select(0, player.duration) }
                Spacer()
                Toggle("循环", isOn: $player.repeats).help("重复播放 A 到 B 之间的音频")
            }.monospacedDigit()
            HStack {
                Button("从 A 播放", systemImage: "backward.end") {
                    player.stop()
                    player.seek(player.lower)
                    player.start()
                }
                Slider(value: $player.speed, in: 0.5...2.0, step: 0.05) { Text("速度") }
                Text(player.speed.formatted(.number.precision(.fractionLength(2))) + "×")
                    .monospacedDigit().fixedSize()
                Button("原速") { player.speed = 1 }
            }
        }
    }

    private var waveform: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = geo.size.height
            let duration = player.duration
            let left = player.lower / duration, right = player.upper / duration
            let cursor = player.time / duration
            ZStack(alignment: .leading) {
                Color.secondary.opacity(0.07)
                Rectangle().fill(Color.accentColor.opacity(0.13))
                    .frame(width: width * (right - left)).offset(x: width * left)
                EnglishWaveform(peaks: peaks).equatable()
                if peaks.isEmpty {
                    Text(waveformIssue ? "无法生成波形，可使用滑块定位。" : "正在计算波形…")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
                }
                Rectangle().fill(.primary).frame(width: 1.5, height: height)
                    .offset(x: min(width - 1.5, width * cursor))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onEnded { value in
                    player.seek(duration * max(0, min(1, value.location.x / width)))
                })
        }
        .frame(minHeight: 38, idealHeight: 62, maxHeight: 88)
        .accessibilityHidden(true)
    }
}

/// Independent from the playhead so the waveform path need not be rebuilt on
/// every screen update. The time slider exposes the same action to VoiceOver.
private struct EnglishWaveform: View, Equatable {
    let peaks: [Float]

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let middle = size.height * 0.5
            let columns = max(1, min(peaks.count, Int(size.width)))
            var path = Path()
            for column in 0..<columns {
                let first = column * peaks.count / columns
                let last = (column + 1) * peaks.count / columns
                let amplitude = max(0.5, CGFloat(peaks[first..<last].max() ?? 0) * middle)
                let x = CGFloat(column) * size.width / CGFloat(columns)
                path.move(to: .init(x: x, y: middle - amplitude))
                path.addLine(to: .init(x: x, y: middle + amplitude))
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 1)
        }
    }
}
