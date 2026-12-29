import AVFoundation
import AppKit
import StudyCore
import StudyStore
import SwiftUI

/// The microphone is never opened when the learning workspace or this sheet
/// appears. Only a deliberate record action can trigger the system prompt.
struct EnglishRecording: View {
    let session: Session
    let track: EnglishTrack
    let player: EnglishPlayback
    let saved: () -> Void

    @State private var request: UUID?
    @State private var recorder: AVAudioRecorder?
    @State private var file: URL?
    @State private var elapsed: TimeInterval = 0
    @State private var level: Double = 0
    @State private var note = ""
    @State private var issue: String?
    @State private var confirming = false
    @State private var previousLoop = false
    @Environment(\.dismiss) private var dismiss

    private var recording: Bool { recorder != nil }
    private var ready: Bool { file != nil && elapsed >= 0.05 && !recording && request == nil }

    var body: some View {
        EnglishForm(
            session: session, title: "跟读录音", submit: "保存录音", dirty: request != nil || file != nil || !note.isEmpty,
            enabled: ready, width: 515, height: 390, save: save
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(track.title).font(.headline).lineLimit(2)
                Text(
                    "原音 " + EnglishSound.description(player.lower) + " – " + EnglishSound.description(player.upper)
                )
                .monospacedDigit().foregroundStyle(.secondary)
                HStack {
                    Button("播放原音") { source() }.disabled(request != nil)
                    if ready {
                        Button("回放") { replay() }
                        Button("原音对比") { source(thenReplay: true) }
                    }
                    if player.playing { Button("停止播放") { player.stop() } }
                }
                Divider()
                HStack {
                    if recording {
                        Button("停止录音", systemImage: "stop.circle.fill") { finish() }
                            .tint(.red).accessibilityIdentifier("english.audio.stopRecording")
                        ProgressView(value: level).accessibilityLabel("麦克风输入电平")
                    } else if request != nil {
                        ProgressView("等待麦克风授权…").controlSize(.small)
                    } else {
                        Button(ready ? "重新录音…" : "开始录音", systemImage: "mic.fill") {
                            if ready { confirming = true } else { request = UUID() }
                        }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("english.audio.startRecording")
                    }
                    Spacer()
                    Text(EnglishSound.description(elapsed)).monospacedDigit()
                }
                TextField("跟读笔记（可选）", text: $note, axis: .vertical)
                    .lineLimit(2...5).disabled(recording)
                if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
                Text("每次最多录制 10 分钟。切换到其他应用时自动停止。只有点“保存录音”才会加入本机私人资料库。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(18)
        }
        .confirmationDialog("重新录制将放弃刚才尚未保存的录音。", isPresented: $confirming) {
            Button("重新录制", role: .destructive) {
                removeTemporary()
                request = UUID()
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            previousLoop = player.repeats
            player.repeats = false
        }
        .onDisappear {
            request = nil
            removeTemporary()
            player.repeats = previousLoop
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if recording { finish() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            if recording { finish() } else { request = nil }
            player.stop()
        }
        .task(id: request) {
            guard let active = request else { return }
            await start(active)
        }
    }

    private func source(thenReplay: Bool = false) {
        player.stop()
        player.seek(player.lower)
        player.start(followedBy: thenReplay ? file : nil)
    }

    private func replay() {
        guard let file else { return }
        do { try player.playTake(file) } catch { issue = error.localizedDescription }
    }

    private func start(_ active: UUID) async {
        player.stop()
        issue = nil
        guard
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        else {
            issue = "未获麦克风权限。请在“系统设置 → 隐私与安全性 → 麦克风”中允许 ReviewPlan。"
            request = nil
            return
        }
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard !Task.isCancelled, request == active else { return }
        guard allowed, NSApplication.shared.isActive else {
            issue = allowed ? "请回到 ReviewPlan 后再开始录音。" : "未获麦克风权限，仍可播放和精听。"
            request = nil
            return
        }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("跟读.m4a")
            file = url
            let mic = try AVAudioRecorder(
                url: url,
                settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100.0,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96_000,
                ])
            mic.isMeteringEnabled = true
            guard mic.prepareToRecord(), mic.record(forDuration: 600) else {
                throw ContentError("跟读", "无法开始录音，请检查输入设备。")
            }
            recorder = mic
            while request == active, !Task.isCancelled, mic.isRecording {
                mic.updateMeters()
                level = min(1, max(0, (Double(mic.averagePower(forChannel: 0)) + 55) / 55))
                elapsed = mic.currentTime
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            if request == active { finish() }
        } catch {
            removeTemporary()
            request = nil
            issue = "录音未开始，请检查麦克风和剩余磁盘空间。"
        }
    }

    private func finish() {
        guard let recorder, let file else { return }
        recorder.stop()
        self.recorder = nil
        request = nil
        do {
            elapsed = try EnglishSound.duration(file)
        } catch {
            issue = "录音不完整或太短。请检查输入设备后重新录制。"
            removeTemporary()
        }
    }

    private func removeTemporary() {
        player.stop()
        recorder?.stop()
        recorder = nil
        if let file {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            self.file = nil
        }
        elapsed = 0
    }

    private func save() {
        guard let file, ready else { return }
        player.stop()
        let start = player.lower, end = player.upper, duration = elapsed, note = note
        session.importLearningMedia(
            from: file, title: "保存跟读录音",
            update: { media, records in
                guard
                    let i = records.english.tracks.firstIndex(where: {
                        $0.id == track.id && $0.mediaID == track.mediaID
                    })
                else { throw EnglishRecord.stale }
                records.english.tracks[i].takes.append(
                    .init(mediaID: media.id, duration: duration, sourceStart: start, sourceEnd: end, note: note))
            },
            onSaved: { _ in
                saved()
                dismiss()
            })
    }
}
