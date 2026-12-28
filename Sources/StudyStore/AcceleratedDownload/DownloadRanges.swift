// Adapted for ReviewPlan from DropSpace 762419298d (Apache-2.0).
// Original download engine derived from NovaClip (MIT). See Docs/Sync/ThirdParty.
// Modified for scoped GitHub/LFS requests, pinned objects and native backpressure.
import Foundation

public struct HTTPByteRange: Codable, Equatable, Sendable {
    public let from: Int64
    public let to: Int64
    public init(from: Int64, to: Int64) { self.from = from; self.to = to }
    public var length: Int64 { to - from + 1 }
    public static func plan(length: Int64, connections: Int, minimumPartSize: Int64 = 2 * 1024 * 1024) throws
        -> [HTTPByteRange]
    {
        guard length > 0, minimumPartSize > 0 else { throw CloudTransportError.invalidObject }
        let count = min(Int64(min(256, max(1, connections))), max(1, length / minimumPartSize))
        let quotient = length / count, remainder = length % count
        var offset: Int64 = 0
        return (0..<count).map { index in
            let size = quotient + (index < remainder ? 1 : 0)
            defer { offset += size }
            return HTTPByteRange(from: offset, to: offset + size - 1)
        }
    }
}
public struct HTTPResumeMetadata: Codable, Sendable {
    public var identity: String
    public var etag: String?
    public var length: Int64?
    public init(identity: String, etag: String?, length: Int64?) {
        self.identity = identity; self.etag = etag; self.length = length
    }
    public static func strongETag(_ value: String?) -> String? {
        guard let value, value.utf8.count >= 2, value.utf8.first == 34, value.utf8.last == 34,
            value.utf8.dropFirst().dropLast().allSatisfy({ $0 >= 33 && $0 != 34 && $0 != 127 })
        else { return nil }
        return value
    }
    public func accepts(offset: Int64, etag responseTag: String?, contentRange: String?, contentLength: Int64?)
        -> Bool
    {
        guard offset > 0, let tag = Self.strongETag(responseTag), tag == etag,
            let range = HTTPContentRange(contentRange), range.from == offset, range.to == range.length - 1
        else { return false }
        return (length == nil || length == range.length)
            && (contentLength == nil || contentLength == range.length - offset)
    }
}
public struct HTTPContentRange: Sendable {
    public let from: Int64, to: Int64, length: Int64
    public init?(_ text: String?) {
        guard let text, let match = text.wholeMatch(of: #/^bytes ([0-9]+)-([0-9]+)/([0-9]+)$/#),
            let from = Int64(match.1), let to = Int64(match.2), let length = Int64(match.3),
            from <= to, to < length
        else { return nil }
        self.from = from; self.to = to; self.length = length
    }
}
public enum DownloadStage: String, Codable, Sendable {
    case checking, queued, waitingConnection, connecting, probing, transferring, retryWaiting, merging, verifying,
        publishing, completed
}
public struct DownloadMetrics: Codable, Sendable {
    public var sequence: UInt64 = 0
    public var stage: DownloadStage = .checking
    public var received: Int64 = 0
    public var total: Int64?
    public var bytesPerSecond: Double = 0
    public var activeConnections: Int = 0
    public var attempt: Int = 1
    public var lastByteAt: Date?
    public init() {}
}

/// Ranges are inclusive. A checkpoint contains only unfilled intervals, never
/// inferred progress from a preallocated file's apparent length.
public struct DownloadRangePlan: Sendable {
    public static let maximumSlices = 512
    public static let minimumTail: Int64 = 16 * 1024
    public let length: Int64
    public let missing: [HTTPByteRange]
    public let written: Int64

    public init(length: Int64, missing: [HTTPByteRange]) throws {
        guard length > 0, missing.count <= Self.maximumSlices else { throw CloudTransportError.invalidObject }
        var sorted: [HTTPByteRange] = [], written = length
        for range in missing.sorted(by: { $0.from < $1.from }) {
            guard range.from >= 0, range.to >= range.from, range.to < length else {
                throw CloudTransportError.invalidObject
            }
            if let previous = sorted.last {
                guard range.from > previous.to else { throw CloudTransportError.invalidObject }
                if range.from == previous.to + 1 {
                    sorted[sorted.count - 1] = .init(from: previous.from, to: range.to)
                    written -= range.length
                    continue
                }
            }
            sorted.append(range)
            written -= range.length
        }
        self.length = length; self.missing = sorted; self.written = written
    }

    public static func divide(_ range: HTTPByteRange, slots: Int, minimum: Int64 = minimumTail) throws
        -> [HTTPByteRange]
    {
        guard range.from >= 0, range.from <= range.to, range.to < Int64.max, slots > 0 else {
            throw CloudTransportError.invalidObject
        }
        return try HTTPByteRange.plan(length: range.length, connections: slots, minimumPartSize: minimum)
            .map { .init(from: $0.from + range.from, to: $0.to + range.from) }
    }

    /// Split large holes, conserving earlier successful writes even when the
    /// live connection setting has changed since the previous process.
    public func resuming(connections: Int, minimum: Int64 = 256 * 1024) throws -> [HTTPByteRange] {
        guard minimum > 0 else { throw CloudTransportError.invalidObject }
        guard connections > 1, (length - written) / 2 >= minimum else { return missing }
        let target = max(minimum, (length - written) / Int64(connections))
        var extra = Self.maximumSlices - missing.count
        var result: [HTTPByteRange] = []
        for range in missing {
            let slots = min(extra + 1, connections, max(1, Int((Double(range.length) / Double(target)).rounded())))
            let segments = try Self.divide(range, slots: slots, minimum: minimum)
            extra -= segments.count - 1
            result += segments
        }
        return result
    }
}
