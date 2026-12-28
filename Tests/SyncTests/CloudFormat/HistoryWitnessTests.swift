import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct HistoryWitnessTests {
    @Test func aChangedDeletionInvalidatesProofForEveryClaimSharingItsSourceAndTheRelatedRestore() throws {
        let f = VaultTestKit(), base = try f.make(asset: true, other: true)
        let removed = try f.deleteLesson(base)
        let restored = try f.format.restore(
            snapshot: removed, historical: base, entityID: f.lesson, baseCommit: VaultTestKit.h1)
        let index = try f.format.validate(restored)
        try f.format.verifyHistory(index, trees: [VaultTestKit.h0: base, VaultTestKit.h1: removed])
        #expect(try index.inheritedProofs(from: restored) == [VaultTestKit.h0, VaultTestKit.h1])
        let tombstone = try #require(index.tombstones.values.first)
        var tampered = restored
        let path = tombstone.path(in: f.manifest)
        var fields = tombstone.fields
        fields["unknownProtection"] = .text("altered record")
        tampered.files[path] = try f.store.store(VaultWire.encode(fields))
        let new = try f.format.validate(tampered)
        #expect(try new.inheritedProofs(from: restored).isEmpty)
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(new, trees: [VaultTestKit.h0: base, VaultTestKit.h1: removed])
        }
        // An unchanged source identity does not authorize an additional restore.
        #expect(try index.inheritedProofs(from: removed) == [VaultTestKit.h0])
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(index, trees: [VaultTestKit.h1: base], inherited: [VaultTestKit.h0])
        }
    }

    @Test func claimCannotLendItsWitnessToAConsumedReceiptOrTheNextArrival() throws {
        let f = VaultTestKit(), name = "inbox/课堂讲义.txt"
        var raw = try f.make()
        raw.files[name] = try f.store.store(Data("课堂讲义".utf8))
        let take = try f.format.claim(snapshot: raw, sourceCommit: VaultTestKit.h0, paths: [name])
        let promoted = try f.format.promote(
            snapshot: take.snapshot, intakeID: take.intake.id,
            destination: .lesson(f.lesson))
        let old = try f.format.validate(promoted.snapshot)
        #expect(try old.inheritedProofs(from: take.snapshot).isEmpty)
        #expect(try old.inheritedProofs(from: promoted.snapshot) == [VaultTestKit.h0])
        var again = promoted.snapshot
        again.files[name] = raw.files[name]
        let next = try f.format.claim(snapshot: again, sourceCommit: VaultTestKit.h2, paths: [name])
        let index = try f.format.validate(next.snapshot)
        let inherited = try index.inheritedProofs(from: promoted.snapshot)
        #expect(inherited == [VaultTestKit.h0])
        try f.format.verifyHistory(index, trees: [VaultTestKit.h2: again], inherited: inherited)
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(index, trees: [VaultTestKit.h2: promoted.snapshot], inherited: inherited)
        }
        #expect(throws: CloudTransportError.historyUnknown) {
            try f.format.verifyHistory(index, trees: [:])
        }
    }
}
