import Foundation
import Testing

@testable import StudyStore

@Test func deniedAssetEvictionsCannotCloseConcurrentReaders() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileTree.ensure(home)
    defer { try? FileManager.default.removeItem(at: home) }
    let id = UUID()
    let data = Data("同时读取的原件".utf8)
    let file = home.appendingPathComponent("fixture.txt")
    try data.write(to: file, options: .withoutOverwriting)
    do {
        let reader = try AssetReaderLease(home: home, id: id, exclusive: false)
        defer { withExtendedLifetime(reader) {} }
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for index in 0..<8 {
                tasks.addTask {
                    for _ in 0..<200 {
                        if index.isMultiple(of: 2) {
                            do {
                                _ = try AssetReaderLease(home: home, id: id, exclusive: true)
                                Issue.record("Exclusive eviction granted while a reader held its lease")
                                return
                            } catch SyncIssue.protected {}
                        } else {
                            guard try FileTree.readFile(file) == data else {
                                Issue.record("An unrelated file changed while another lease was refused")
                                return
                            }
                        }
                    }
                }
            }
            try await tasks.waitForAll()
        }
    }
    let exclusive = try AssetReaderLease(home: home, id: id, exclusive: true)
    defer { withExtendedLifetime(exclusive) {} }
    #expect(throws: SyncIssue.protected) { try AssetReaderLease(home: home, id: id, exclusive: false) }
}
