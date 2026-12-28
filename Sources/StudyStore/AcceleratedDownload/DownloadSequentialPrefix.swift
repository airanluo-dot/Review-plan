import Foundation

/// A strong validator lets an interrupted HTTP 200 join the same durable
/// interval format as a parallel transfer. Never infer a prefix from length.
/// CloudReceiver owns exactly one writer until its terminal callback.
protocol DownloadStreamWriter: AnyObject {
    func append(_ bytes: Data) throws
    func finish() throws
}

extension CloudObjectWriter: DownloadStreamWriter {}

final class DownloadSequentialPrefix: DownloadStreamWriter {
    private let file: DownloadRangeFile
    private let lease: DownloadStagingLease?
    private let output: URL
    private let oid: String
    private let git: Bool
    private let fromPublicLink: Bool
    private var position: Int64 = 0
    private var lastCheckpoint = ContinuousClock.now
    private var installed = false

    init(output: URL, size: Int64, oid: String, git: Bool, tag: String, locked: Bool, publicSource: String? = nil)
        throws
    {
        guard size > 0, HTTPResumeMetadata.strongETag(tag) != nil,
            GitBlobHash.valid(oid, length: git ? 40 : 64), !FileManager.default.fileExists(atPath: output.path)
        else { throw CloudTransportError.invalidObject }
        let folder = output.deletingLastPathComponent()
        let files = try DownloadFiles(staging: folder.appendingPathComponent(".review-\(oid)"))
        self.lease = locked ? nil : try DownloadStagingLease(files)
        self.output = output
        self.oid = oid
        self.git = git
        fromPublicLink = publicSource != nil
        // The server has sent a fresh representation starting at zero.
        // No part of an earlier 200/206 can be combined with this response.
        try files.cleanRanges()
        file = try DownloadRangeFile(files: files, oid: oid, etag: tag, length: size, source: publicSource ?? "")
    }

    func append(_ bytes: Data) throws {
        try file.write(bytes, at: position)
        position += Int64(bytes.count)
        if lastCheckpoint.duration(to: .now) >= .seconds(3) {
            try checkpoint()
            lastCheckpoint = .now
        }
    }

    private func checkpoint() throws {
        let remaining: [HTTPByteRange] =
            position < file.plan.length
            ? [.init(from: position, to: file.plan.length - 1)] : []
        try file.save(remaining, cancellable: false)
    }

    func finish() throws {
        guard position == file.plan.length else { throw CloudTransportError.network }
        do {
            if fromPublicLink {
                try file.finishPublic(to: output)
            } else {
                try file.finish(to: output, oid: oid, git: git)
            }
        } catch CloudTransportError.invalidObject {
            position = 0
            throw CloudTransportError.invalidObject
        }
        installed = true
    }

    deinit {
        // Final cancellation also checkpoints on a cancelled task. A missed
        // final save can lose progress only back to the last fsynced receipt.
        let partial = !installed && position > 0 && position < file.plan.length
        if partial { try? checkpoint() }
        try? file.handle.close()
        if !partial { try? file.files.cleanRanges() }
        withExtendedLifetime(lease) {}
    }
}
