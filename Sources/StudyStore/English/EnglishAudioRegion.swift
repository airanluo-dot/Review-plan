import Foundation
import StudyCore

/// Half-open audio frame range. Splitting avoids integer truncation in
/// AVAudioPlayerNode's UInt32 frameCount for long classroom recordings.
public struct EnglishAudioRegion: Sendable, Equatable {
    public struct Chunk: Sendable, Equatable {
        public let start: Int64
        public let length: UInt32
    }

    public let first: Int64
    public let end: Int64
    public let sampleRate: Double

    public init(start: TimeInterval, end: TimeInterval, frames: Int64, sampleRate: Double) throws {
        guard (8_000...192_000).contains(sampleRate), frames > 0, (0...604_800).contains(start),
            (0...604_800).contains(end), start < end, end <= Double(frames) / sampleRate + 0.001
        else { throw ContentError("精听", "录音时长或播放范围无效。") }
        let firstFrame = Int64((start * sampleRate).rounded())
        let lastFrame = min(frames, Int64((end * sampleRate).rounded()))
        guard firstFrame < lastFrame else { throw ContentError("精听", "播放范围太短。") }
        self.first = firstFrame
        self.end = lastFrame
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval { Double(end - first) / sampleRate }

    public var chunks: [Chunk] {
        var items = [Chunk]()
        var start = first
        while start < end {
            let length = min(Int64(Int32.max), end - start)
            items.append(.init(start: start, length: UInt32(length)))
            start += length
        }
        return items
    }
}
