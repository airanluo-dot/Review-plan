import Foundation
import StudyCore
import Testing

@testable import StudyStore

@Suite struct ConnectionRaceTests {
    @Test(arguments: [true, false])
    func pauseAndDisconnectDuringResumeCannotBeUndoneByLateSuccess(_ disconnect: Bool) async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.store.pauseCloud(true)
        try await lab.edit(lesson, "暂停时的本地修改")
        let prior = try await lab.store.cloudSummary()
        await hub.onAuthorize { try await lab.store.pauseCloud(true, disconnect: disconnect) }
        await #expect(throws: (any Error).self) { try await lab.coordinator.reconnect() }
        let after = try await lab.store.cloudSummary()
        #expect(after.binding?.paused == true)
        #expect(after.binding?.disconnected == disconnect)
        #expect(after.pending.map(\.id) == prior.pending.map(\.id))
        #expect(try await lab.current().blocks[0].text == "暂停时的本地修改")
        #expect(await hub.accepted == 1)
        try await lab.reopen().reconnect()
        #expect(try await lab.reopen().synchronize().phase == .synced)
        #expect(await hub.accepted == 2)
    }

    @Test func resumeHoldsOneWriterLeaseButDoesNotBlockTheEditor() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        let lesson = try await lab.seed()
        try await lab.connect()
        try await lab.store.pauseCloud(true, disconnect: true)
        await hub.onAuthorize {
            await #expect(throws: SyncIssue.busy) { try await lab.reopen().reconnect() }
            try await lab.edit(lesson, "另一窗口在核对期间写入")
        }
        try await lab.coordinator.reconnect()
        let state = try await lab.store.cloudSummary()
        #expect(state.binding?.paused == false && state.binding?.disconnected == false)
        #expect(state.pending.count == 1)
        #expect(try await lab.current().blocks[0].text == "另一窗口在核对期间写入")
        #expect(try await lab.coordinator.synchronize().phase == .synced)
    }

    @Test func retryDeadlineOnResumeSurvivesProcessRestart() async throws {
        let hub = MemoryRemote(), lab = try Lab(hub)
        await hub.setup(try emptyVault())
        _ = try await lab.seed()
        try await lab.connect()
        try await lab.store.pauseCloud(true)
        let until = Date().addingTimeInterval(170)
        await hub.onAuthorize { throw CloudTransportError.rateLimited(until: until) }
        await #expect(throws: CloudTransportError.rateLimited(until: until)) {
            try await lab.coordinator.reconnect()
        }
        let calls = await hub.authorizations
        await #expect(throws: CloudTransportError.rateLimited(until: until)) { try await lab.reopen().reconnect() }
        #expect(await hub.authorizations == calls)
        #expect(try await lab.store.cloudSummary().binding?.paused == true)
    }
}
