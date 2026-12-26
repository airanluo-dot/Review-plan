import AVFoundation
import AppKit
import SwiftUI

/// Present with .sheet. Only a local URL chosen by the library enters this view.
struct AttachmentPreview: View {
    let url: URL

    var body: some View {
        AttachmentSheet(url: url)
            .id(url)
    }
}

private struct AttachmentSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var preview: PreparedAttachment?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(url.lastPathComponent, systemImage: "paperclip")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.lastPathComponent)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("关闭附件预览 (Esc)")
                    .accessibilityIdentifier("attachment-close")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: 440, idealWidth: 780, maxWidth: .infinity,
            minHeight: 320, idealHeight: 550, maxHeight: .infinity
        )
        .task(id: attempt) {
            failure = nil
            do {
                preview = try await PreparedAttachment.load(url)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let preview {
            switch preview {
            case .pdf(let document):
                AttachmentPDF(document: document, name: url.lastPathComponent)
            case .image(let image, let side):
                AttachmentImage(image: image, originalSide: side, name: url.lastPathComponent)
            case .text(let string):
                AttachmentText(string: string, name: url.lastPathComponent)
            case .audio(let player):
                AttachmentAudio(player: player, name: url.lastPathComponent)
            }
        } else if let failure {
            ContentUnavailableView {
                Label("无法预览附件", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure + "预览没有改动原件。")
                    .textSelection(.enabled)
            } actions: {
                Button("重试") { attempt += 1 }
            }
        } else {
            ProgressView("正在读取附件…")
        }
    }
}

struct AttachmentNativeView<Native: NSView>: NSViewRepresentable {
    let view: Native
    func makeNSView(context: Context) -> Native { view }
    func updateNSView(_ view: Native, context: Context) {}
}

enum AttachmentZoom { case decrease, increase, actual, fit }

struct AttachmentZoomBar: View {
    let scale: CGFloat
    let limits: ClosedRange<CGFloat>
    let change: (AttachmentZoom) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button("缩小", systemImage: "minus.magnifyingglass") { change(.decrease) }
                .labelStyle(.iconOnly)
                .keyboardShortcut("-", modifiers: .command)
                .disabled(scale <= limits.lowerBound)
                .help("缩小 (⌘−)")
            Menu {
                Button("实际大小") { change(.actual) }
                    .keyboardShortcut("0", modifiers: .command)
                Button("适合窗口") { change(.fit) }
            } label: {
                Text(Double(scale).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
            .fixedSize()
            .accessibilityLabel("缩放比例")
            .accessibilityValue(Double(scale).formatted(.percent.precision(.fractionLength(0))))
            Button("放大", systemImage: "plus.magnifyingglass") { change(.increase) }
                .labelStyle(.iconOnly)
                .keyboardShortcut("=", modifiers: .command)
                .disabled(scale >= limits.upperBound)
                .help("放大 (⌘=)")
            Button("适合窗口", systemImage: "arrow.up.left.and.arrow.down.right") { change(.fit) }
                .labelStyle(.iconOnly)
                .help("适合窗口")
        }
    }
}

private struct AttachmentText: NSViewRepresentable {
    let string: String
    let name: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let field = scroll.documentView as? NSTextView {
            field.isEditable = false
            field.isSelectable = true
            field.isRichText = false
            field.usesFindBar = true
            field.font = .preferredFont(forTextStyle: .body)
            field.textContainerInset = NSSize(width: 20, height: 20)
            field.setAccessibilityLabel(name)
            field.string = string
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

private struct AttachmentAudio: View {
    let player: AVAudioPlayer
    let name: String
    @State private var playing = false
    @State private var elapsed: TimeInterval = 0
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(name).font(.headline).lineLimit(2)
            HStack {
                Button {
                    if playing {
                        player.pause()
                        playing = false
                    } else {
                        error = nil
                        if elapsed >= player.duration { player.currentTime = 0 }
                        playing = player.play()
                        if !playing { error = "无法播放音频。请检查输出设备后重试。" }
                    }
                } label: {
                    Label(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly)
                }
                .keyboardShortcut(.space, modifiers: [])
                .help(playing ? "暂停（空格）" : "播放（空格）")
                Slider(
                    value: Binding(
                        get: { elapsed },
                        set: {
                            player.currentTime = $0
                            elapsed = $0
                        }), in: 0...player.duration
                ) { Text("播放位置") }
                .labelsHidden()
                .accessibilityValue(clock(elapsed))
                Text(clock(elapsed) + " / " + clock(player.duration))
                    .monospacedDigit()
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .padding(24)
        .frame(maxWidth: 510)
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled {
                if !player.isPlaying {
                    elapsed = player.duration
                    playing = false
                    return
                }
                elapsed = min(player.currentTime, player.duration)
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
        .onDisappear { player.stop() }
    }

    private func clock(_ time: TimeInterval) -> String {
        let seconds = time.isFinite ? Int(max(0, min(time, Double(Int32.max)))) : 0
        return String(format: "%ld:%02ld", seconds / 60, seconds % 60)
    }
}
