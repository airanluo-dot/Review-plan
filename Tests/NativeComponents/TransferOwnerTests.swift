import Foundation
import StudyCore
import StudyStore
import Testing

@testable import ReviewPlanPresentation

private actor OwnerEvidence {
    private(set) var events = [(DownloadOwner?, DownloadPurpose, UUID?, String)]()
    func record(_ object: String) {
        events.append((DownloadOwner.current, DownloadPurpose.current, DownloadPurpose.originalID, object))
    }
}

extension NativeSyncTests {
    @Test func firstPinnedTransferUsesTheNewBindingAndOriginalID() async throws {
        let sender = try PresentationHost(), receiver = try PresentationHost()
        defer { sender.finish(); receiver.finish() }
        let server = CloudFixture.remote
        let lesson = try await sender.seed()
        let source = sender.root.appendingPathComponent("选修材料.txt")
        let bytes = Data(repeating: 66, count: 64011)
        try bytes.write(to: source)
        _ = try await sender.library.attach([source], lesson: lesson.id)
        let sent = try await CloudFixture.service(sender.library).synchronize()
        let item = try #require(sent.assets.first)
        let evidence = OwnerEvidence()
        await server.observeDownloads { oid in await evidence.record(oid) }
        let app = receiver.model
        try await receiver.refresh()
        let old = app.downloadOwner
        let service = try app.coordinator()
        let plan = try await DownloadOwner.$current.withValue(old) {
            try await service.preview(MemoryRemote.repo, branch: "main", options: .init(keepOffline: true))
        }
        #expect(old.bindingID == nil && app.binding == nil)
        let before = await evidence.events
        #expect(!before.isEmpty && before.allSatisfy { $0.0 == old && $0.1 == .preview })
        _ = try await DownloadOwner.$current.withValue(old) {
            try await app.confirmConnection(plan, using: service, confirmPublic: false, confirmDuplicate: false) {
                #expect(app.binding?.id == plan.id)
            }
        }
        let visible = app.downloadOwner
        let all = await evidence.events
        await server.observeDownloads(nil)
        let transfers = all.filter { $0.1 == .original }
        #expect(transfers.count == 1)
        #expect(transfers.first?.0 == visible && transfers.first?.2 == item.id)
        #expect(visible.bindingID == plan.id && old != visible)
        #expect(try Data(contentsOf: receiver.library.root.appendingPathComponent(item.path)) == bytes)
        print("NATIVE_OWNER unbound-preview=\(before.count) bound-originals=\(transfers.count) retained-id=true")
    }

    @Test(arguments: ["suspend", "shutdown", "disconnect", "caller-cancel"])
    func latePreviewCannotOutliveItsOwner(_ interruption: String) async throws {
        let host = try PresentationHost()
        defer { host.finish() }
        _ = try await host.seed()
        let app = host.model
        let context = app.downloadOwner
        let worker = Task {
            try await app.withDependentTransfer(owner: context) {
                #expect(DownloadOwner.current == context)
                // An underlying API may finish despite cancellation. Its
                // return value must not become a preview in a different scope.
                try? await Task.sleep(for: .seconds(8))
                return "late result"
            }
        }
        try await host.waitFor { app.dependentCount == 1 }
        switch interruption {
        case "suspend": app.suspendForSleep()
        case "shutdown": app.shutdown()
        case "disconnect": app.pause(disconnect: true)
        default: worker.cancel()
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
        #expect(app.dependentCount == 0)
        if interruption == "disconnect" {
            try await host.waitFor { app.binding?.disconnected == true }
        }
        await #expect(throws: CancellationError.self) {
            try await app.withDependentTransfer(owner: .local(profile: UUID().uuidString)) {
                Issue.record("An unrelated owner acquired the transfer")
            }
        }
    }
}
