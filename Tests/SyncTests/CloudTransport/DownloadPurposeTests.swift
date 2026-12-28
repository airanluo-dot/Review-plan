import Foundation
import Testing

@testable import StudyStore

@Suite struct DownloadPurposeTests {
    private func owner(_ root: URL, user: Int64 = 42) -> DownloadOwner {
        DownloadOwner(profile: "fixture", libraryID: "fixture", userID: user, bindingID: nil, base: root)
    }

    /// Build an ordinary persisted pause without keeping an application
    /// process or its non-serializable operation alive.
    private func persisted(
        _ owner: DownloadOwner, kind: DownloadKind = .lfs, purpose: DownloadPurpose, original: UUID? = nil,
        status: DownloadStatus = .paused
    ) throws -> DownloadJob {
        let key = DownloadJob.key(git: kind != .lfs, oid: RPFixture.base, size: 19, readOnly: kind == .readOnly)
        var row = DownloadPurpose.$current.withValue(purpose) {
            DownloadPurpose.$originalID.withValue(original) {
                DownloadJob(owner: owner, kind: kind, identity: key)
            }
        }
        row.state = status
        row.metrics.total = 19
        row.metrics.received = 7
        try FileTree.ensure(owner.directory)
        try FileTree.write(
            JSONEncoder().encode(row), path: row.id.uuidString.lowercased() + ".json", root: owner.directory)
        return row
    }

    @Test func inactiveHistoryActionsDoNotCreateAQueuedTaskOrOverwriteAnotherOwner() async throws {
        for purpose in [DownloadPurpose.history, .conflict, .inbox, .preview, .readOnly, .original, .trash] {
            let sandbox = try RPFixture.folder()
            defer { try? FileManager.default.removeItem(at: sandbox) }
            let original = UUID()
            let local = owner(sandbox)
            let other = owner(sandbox, user: 99)
            let kind: DownloadKind = purpose == .readOnly ? .readOnly : .lfs
            let row = try persisted(local, kind: kind, purpose: purpose, original: original)
            let history = DownloadHistory()
            #expect(try await history.resumeIfActive(row.id, owner: local) == false)
            let untouched = try await history.job(row.id, owner: local)
            #expect(untouched.state == .paused && untouched.updated == row.updated)
            do {
                try await history.allowRetryFromSource(row.id, owner: other)
                Issue.record("A different account modified the row")
            } catch DownloadJobError.unknown {}
            try await history.allowRetryFromSource(row.id, owner: local)
            let fresh = DownloadHistory()
            let restored = try await fresh.job(row.id, owner: local)
            #expect(restored.purpose == purpose && restored.state == .interrupted)
            #expect(restored.metrics.received == 7 && restored.metrics.total == 19)
            let storedID = purpose == .original || purpose == .trash ? original : nil
            #expect(restored.originalID == storedID)
            #expect(try await fresh.page(owner: local).live.isEmpty)
            let journal = local.directory.appendingPathComponent(row.id.uuidString.lowercased() + ".json")
            let text = String(decoding: try Data(contentsOf: journal), as: UTF8.self)
            #expect(!text.contains(sandbox.path) && !text.contains("https:") && !text.contains("Authorization"))
            #expect(!text.contains("retryID"))
        }
    }

    @Test func retryGrantRestartsOnlyItsExactPausedTaskAndPreservesTheOriginalIdentity() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = owner(root), original = UUID()
        let initial = try persisted(local, purpose: .original, original: original)
        let history = DownloadHistory()
        let attempt: @Sendable () async throws -> CloudResponse = {
            try await history.transport(owner: local, git: false, oid: RPFixture.base, size: 19) { id in
                #expect(id == initial.id)
                let row = try await history.job(id, owner: local)
                #expect(row.state == .running)
                #expect(row.purpose == .original && row.originalID == original)
                do {
                    try await history.allowRetryFromSource(id, owner: local)
                    Issue.record("An active worker lost its task record")
                } catch DownloadJobError.busy {}
                return CloudResponse(status: 200)
            }
        }
        do {
            _ = try await DownloadPurpose.$retryID.withValue(UUID()) { try await attempt() }
            Issue.record("An unrelated retry grant resumed a paused job")
        } catch DownloadJobError.paused {}
        #expect(try await history.job(initial.id, owner: local).state == .paused)
        let accepted = try await DownloadPurpose.$retryID.withValue(initial.id) { try await attempt() }
        #expect(accepted.status == 200)
        let end = try await DownloadHistory().job(initial.id, owner: local)
        #expect(end.state == .completed && end.originalID == original)
        do {
            try await history.allowRetryFromSource(initial.id, owner: local)
            Issue.record("A terminal task became eligible for retry")
        } catch DownloadJobError.busy {}
    }

    @Test func oldRedactedRowsRemainReadableAndTheWireKindOverridesAmbientPurpose() throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = owner(root)
        for kind in [DownloadKind.git, .lfs, .link, .readOnly] {
            let row = DownloadPurpose.$current.withValue(.original) {
                DownloadPurpose.$originalID.withValue(UUID()) {
                    DownloadJob(owner: local, kind: kind, identity: String(repeating: "a", count: 64))
                }
            }
            let value = try JSONEncoder().encode(row)
            var raw = try #require(try JSONSerialization.jsonObject(with: value) as? [String: Any])
            raw["source"] = nil
            raw["originalID"] = nil
            let original = try JSONDecoder().decode(
                DownloadJob.self, from: JSONSerialization.data(withJSONObject: raw))
            #expect(original.id == row.id && original.originalID == nil)
            switch kind {
            case .link: #expect(row.purpose == .link && original.purpose == .link && row.originalID == nil)
            case .readOnly:
                #expect(row.purpose == .readOnly && original.purpose == .readOnly && row.originalID == nil)
            case .git, .lfs: #expect(row.purpose == .original && original.purpose == .synchronization)
            }
        }
    }
}
