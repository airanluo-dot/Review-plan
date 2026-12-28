import Foundation
import StudyCore

extension CloudFiles {
    /// Called with both write.lock and a nonblocking publication lease. A
    /// download owner cannot disappear and start a new install during repair.
    /// No receipt, object, or original is modified by this transition.
    func recoverDownloads(in table: inout CloudAssets, binding: CloudBinding) throws {
        let ledger = try HydrationLedger.load(self, binding: binding)
        var changed = false
        for (id, item) in table.items where item.availability == .downloading || item.transfer != nil {
            guard item.availability == .downloading, let ticket = ledger.tickets[id],
                item.transfer == ticket.id, item.blob == ticket.blob,
                item.attachment.contentHash.hex == ticket.digest
            else {
                throw ContentError("附件", "上次下载记录与原件版本不一致，已保留断点和原文件。")
            }
            table.items[id]?.availability = .failed
            table.items[id]?.transfer = nil
            table.items[id]?.error = "上次下载被中断。可点“下载”继续核对并补齐原件。"
            changed = true
        }
        if changed { try put(table, CloudPaths.assets) }
    }
}

extension CloudCoordinator {
    /// The caller owns the cross-process lease. This also covers a headless
    /// restart where no UI has requested a summary yet.
    func recoverPriorTransfers(_ expected: CloudBinding) throws {
        let path = try CloudPaths.relative(CloudPaths.hydration)
        guard FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) else { return }
        try journal.locked {
            guard let live = try files.binding(), live.id == expected.id, live.key == expected.key,
                live.credentialContext == expected.credentialContext
            else { throw SyncIssue.changed }
            var table = try files.assets()
            if table.items.values.contains(where: { $0.transfer != nil || $0.availability == .downloading }) {
                try files.recoverDownloads(in: &table, binding: live)
            }
        }
    }
}
