import Foundation
import StudyCore
import Testing

@testable import StudyStore

enum SyncFixtures {
    static var project: URL {
        if let root = ProcessInfo.processInfo.environment["REVIEWPLAN_SOURCE_ROOT"] {
            return URL(fileURLWithPath: root)
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    static var vault: URL { project.appendingPathComponent("Docs/Sync/examples/vault") }
}

@Test func originalVaultUsesNativeContentParser() throws {
    let files = try FileTree.read(SyncFixtures.vault.appendingPathComponent("content"))
    let catalog = try Catalog(files: files)
    let lesson = try #require(catalog.lessons.first)
    #expect(catalog.courses.count == 1)
    #expect(lesson.id.uuidString.lowercased() == "b2fd692c-bbaf-480c-8141-70a02e50b74a")
    #expect(lesson.blocks.first?.attachments == lesson.attachments)
    let attachment = try #require(lesson.attachments.first)
    let original = try #require(files[attachment])
    #expect(Digest.of(original) == "2651f2418c46daa1b21c6e07c69adf3de59efdbe2f848e7ca4435b09a33c793f")
}
