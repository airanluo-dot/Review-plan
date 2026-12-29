import AVFoundation
import Accelerate
import Foundation
import Observation
import StudyCore
import StudyStore

enum EnglishSound {
    static func description(_ duration: TimeInterval) -> String {
        let safe = duration.isFinite ? min(604_800, max(0, duration)) : 0
        let seconds = Int(safe)
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02d:%02d.%d", seconds / 60, seconds % 60, Int(safe * 10) % 10)
    }

    static func open(_ url: URL) throws -> AVAudioFile {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw ContentError("精听", "只能读取这台 Mac 上的音频文件。")
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard (1...2).contains(format.channelCount), (8_000...192_000).contains(format.sampleRate),
            (0.05...604_800).contains(Double(file.length) / format.sampleRate)
        else { throw ContentError("精听", "请选择单声道或双声道音频，采样率需在 8 至 192 kHz 之间。") }
        return file
    }

    static func duration(_ url: URL) throws -> TimeInterval {
        let file = try open(url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// One reusable PCM buffer, independent of source length. Downsample to
    /// peaks, retaining transients across every channel and every bucket.
    static func waveform(_ url: URL) throws -> [Float] {
        let file = try open(url)
        let format = file.processingFormat
        let frames = file.length
        let stride = max(1, (frames + 2_047) / 2_048)
        let count = Int((frames + stride - 1) / stride)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
            throw ContentError("音频", "无法分配波形缓冲区。")
        }
        var peaks = [Float](repeating: 0, count: count)
        var index: Int64 = 0
        while index < frames {
            try Task.checkCancellation()
            let amount = min(frames - index, Int64(buffer.frameCapacity))
            try file.read(into: buffer, frameCount: AVAudioFrameCount(amount))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            var offset = 0
            let length = Int(buffer.frameLength)
            while offset < length, index < frames {
                let column = Int(index / stride)
                let segment = min(length - offset, Int(stride - index % stride))
                for channel in 0..<Int(format.channelCount) {
                    var peak: Float = 0
                    vDSP_maxmgv(channels[channel].advanced(by: offset), 1, &peak, vDSP_Length(segment))
                    if peak.isFinite { peaks[column] = max(peaks[column], min(1, peak)) }
                }
                offset += segment
                index += Int64(segment)
            }
        }
        guard index > 0 else { throw ContentError("精听", "音频没有可读取的采样。") }
        return peaks
    }
}

/// Audio is scheduled in source frames. The screen refresh task only reads
/// the playhead. It never chooses when to stop, repeat or switch recordings.
@MainActor @Observable
final class EnglishPlayback {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let file: AVAudioFile
    private let sampleRate: Double
    @ObservationIgnored private var nextTake: AVAudioPlayer?
    @ObservationIgnored private var replay: AVAudioPlayer?
    private var connected = false
    private var startPosition: TimeInterval = 0
    private var firstLength: TimeInterval = 0
    private var looping = false
    private(set) var ticket = UUID()
    private(set) var playing = false
    private(set) var playingTake = false
    private(set) var time: TimeInterval = 0
    let duration: TimeInterval
    private(set) var lower: TimeInterval = 0
    private(set) var upper: TimeInterval
    var issue: String?
    var speed = 1.0 { didSet { pitch.rate = Float(speed) } }
    var repeats = false {
        didSet {
            if playing && !playingTake { start() }
        }
    }

    init(url: URL) throws {
        let audio = try EnglishSound.open(url)
        let rate = audio.processingFormat.sampleRate
        let length = Double(audio.length) / rate
        file = audio
        sampleRate = rate
        duration = length
        upper = length
        engine.attach(node)
        engine.attach(pitch)
    }

    /// Browsing captions and the waveform must also work on a Mac without
    /// an output device. Build the output graph only on a play command.
    private func connectOutput() throws {
        let output = engine.outputNode.outputFormat(forBus: 0)
        guard output.sampleRate.isFinite, output.sampleRate > 0, output.channelCount > 0 else {
            throw ContentError("精听", "请先连接音频输出设备。")
        }
        guard !connected else { return }
        engine.connect(node, to: pitch, format: file.processingFormat)
        engine.connect(pitch, to: engine.mainMixerNode, format: file.processingFormat)
        connected = true
    }

    func select(_ start: TimeInterval, _ end: TimeInterval) {
        stop()
        guard start >= 0, end <= duration + 0.001, end - start >= 0.05 else {
            issue = "请检查起止点，至少相隔 0.05 秒。"
            return
        }
        issue = nil
        lower = start
        upper = min(duration, end)
        time = start
    }

    func seek(_ position: TimeInterval) {
        let resume = playing && !playingTake
        stop()
        time = min(duration, max(0, position))
        if resume && time >= lower && time < upper { start() }
    }

    func toggle() {
        if playing { stop() } else { start() }
    }

    func start(followedBy takeURL: URL? = nil) {
        stop()
        issue = nil
        if time < lower || time >= upper - 0.01 { time = lower }
        startPosition = time
        looping = repeats && takeURL == nil
        let current = ticket
        do {
            if let takeURL {
                guard takeURL.isFileURL, (takeURL.host ?? "").isEmpty,
                    takeURL.query == nil, takeURL.fragment == nil
                else { throw ContentError("跟读", "只能回放这台 Mac 上的跟读录音。") }
                nextTake = try AVAudioPlayer(contentsOf: takeURL)
                guard nextTake?.prepareToPlay() == true else { throw ContentError("跟读", "无法准备回放录音。") }
            }
            let region = try EnglishAudioRegion(
                start: time, end: upper, frames: file.length, sampleRate: sampleRate)
            firstLength = region.duration
            if !engine.isRunning {
                try connectOutput()
                try engine.start()
            }
            enqueue(region, ticket: current)
            if looping { try enqueueLoop(current) }
            try node.playAudio()
            playing = true
        } catch {
            issue = "无法播放所选内容。请检查输出设备和原件。"
            stop()
        }
    }

    private func enqueueLoop(_ current: UUID) throws {
        let region = try EnglishAudioRegion(start: lower, end: upper, frames: file.length, sampleRate: sampleRate)
        enqueue(region, ticket: current)
    }

    private func enqueue(_ region: EnglishAudioRegion, ticket: UUID) {
        let chunks = region.chunks
        for (index, chunk) in chunks.enumerated() {
            let isLast = index + 1 == chunks.count
            node.scheduleSegment(
                file, startingFrame: chunk.start, frameCount: chunk.length, at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                guard isLast else { return }
                Task { @MainActor in self?.completed(ticket) }
            }
        }
    }

    private func completed(_ id: UUID) {
        guard ticket == id, playing else { return }
        if looping {
            do { try enqueueLoop(id) } catch { issue = error.localizedDescription; stop() }
        } else {
            time = upper
            let follow = nextTake
            stop()
            if let follow { playTake(follow) }
        }
    }

    func playTake(_ url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.query == nil, url.fragment == nil else {
            throw ContentError("跟读", "只能回放这台 Mac 上的跟读录音。")
        }
        stop()
        playTake(try AVAudioPlayer(contentsOf: url))
    }

    private func playTake(_ player: AVAudioPlayer) {
        issue = nil
        replay = player
        player.currentTime = 0
        playingTake = player.play()
        playing = playingTake
        if !playing { issue = "无法回放录音，请检查输出设备。" }
    }

    func inspect() {
        if playingTake {
            if replay?.isPlaying != true { stop() }
        } else if playing {
            guard engine.isRunning else { stop(); issue = "音频设备已改变，请重新播放。"; return }
            guard let clock = node.lastRenderTime, let elapsed = node.playerTime(forNodeTime: clock),
                elapsed.sampleRate > 0
            else { return }
            let seconds = max(0, Double(elapsed.sampleTime) / elapsed.sampleRate)
            if seconds < firstLength {
                time = min(upper, startPosition + seconds)
            } else if looping {
                time = lower + (seconds - firstLength).truncatingRemainder(dividingBy: upper - lower)
            } else {
                time = upper
            }
        }
    }

    func stop() {
        ticket = UUID()
        // A device change may already have stopped the engine. Explicitly
        // clear queued segments before resuming on a different output.
        if engine.isRunning || node.isPlaying || (playing && !playingTake) { node.stop() }
        if engine.isRunning { engine.pause() }
        replay?.stop()
        replay = nil
        nextTake = nil
        playing = false
        playingTake = false
    }
}
