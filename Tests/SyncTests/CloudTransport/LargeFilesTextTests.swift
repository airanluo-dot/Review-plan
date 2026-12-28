import Foundation
import StudyCore
import Testing

@testable import StudyStore

#if os(macOS)
import CryptoKit
import Darwin
#endif

@Suite struct LargeFilesTextTests {
    @Test func everyUTF8BoundaryAndReplacedFileFailsClosed() throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("原件.txt")
        for scalar in ["é", "汉", "🧮"] {
            let encoded = Data(scalar.utf8)
            for split in 1..<encoded.count {
                let prefix = Data(repeating: 65, count: (768 << 10) - split)
                try (prefix + encoded + Data("结尾".utf8)).write(to: file, options: .atomic)
                let source = try DiskFile(file)
                try source.validateAttachment(path: "原件.txt")
                try source.validateAttachment(path: "原件.md")
                try (prefix + encoded.prefix(split)).write(to: file, options: .atomic)
                #expect(throws: ContentError.self) { try DiskFile(file).validateAttachment(path: "原件.txt") }
                #expect(throws: ContentError.self) { try source.validateAttachment(path: "原件.md") }
            }
        }
        for invalid: [UInt8] in [
            [0], [0xf0, 0x90, 0x80], [0xc0, 0x80], [0xe4, 65, 0x80], [0x80], [0xed, 0xa0, 0x80],
        ] {
            let bytes = Data(repeating: 65, count: (768 << 10) - 1) + Data(invalid)
            try bytes.write(to: file, options: .atomic)
            #expect(throws: ContentError.self) { try DiskFile(file).validateAttachment(path: "原件.txt") }
        }
        try Data(repeating: 65, count: 2 << 20).write(to: file, options: .atomic)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var changed = false
        #expect(throws: CloudTransportError.invalidObject) {
            try GitBlobHash.read(
                file, header: { _ in },
                consume: { _ in
                    if !changed {
                        changed = true
                        try output.write(contentsOf: Data("B".utf8))
                        try output.synchronize()
                    }
                })
        }
        #expect(changed)
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_LARGE_TEXT"] == "1"))
    func giantUTF8OriginalHasBoundedPeakAndExactImportExport() async throws {
        let root = try RPFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("中文录音转写.txt")
        let content = root.appendingPathComponent("vault")
        let personal = root.appendingPathComponent("private")
        try FileTree.ensure(content)
        // A Chinese scalar starts one byte before the 768 KiB boundary.
        let prefix = Data(repeating: 65, count: (768 << 10) - 1)
        let text = Data(String(repeating: "讲🧮义\n", count: 119_159).utf8)
        var digest = SHA256()
        digest.update(data: prefix)
        try prefix.write(to: source)
        let writer = try FileHandle(forWritingTo: source)
        try writer.seekToEnd()
        for _ in 0..<208 {
            try writer.write(contentsOf: text)
            digest.update(data: text)
        }
        try writer.close()
        let expected = digest.finalize().map { String(format: "%02x", $0) }.joined()
        func peak() throws -> Int {
            var sample = rusage()
            guard getrusage(RUSAGE_SELF, &sample) == 0 else { throw CloudTransportError.disk }
            return sample.ru_maxrss
        }
        let before = try peak()
        let beginning = ContinuousClock.now
        let file = try DiskFile(source)
        try file.validateAttachment(path: source.lastPathComponent)
        let validation = try peak()
        let checked = beginning.duration(to: .now)
        #expect(file.sha256 == expected)
        #expect(file.size > 256 << 20)
        let library = Library(root: content, home: personal)
        let plan = try await library.check(urls: [source])
        #expect(plan.stagedStreams.count == 1)
        #expect(plan.staged.values.allSatisfy { $0.count < 16384 })
        let result = try await library.apply(plan)
        let attachment = try #require(result.catalog.lessons.first?.attachments.first)
        #expect(result.assetRevisions[attachment] == expected)
        let shared = root.appendingPathComponent("export")
        try await library.export(to: shared, includePersonal: false)
        #expect(try GitBlobHash.sha256(file: shared.appendingPathComponent(attachment)) == expected)
        let after = try peak()
        #expect(validation - before < 64 << 20)
        #expect(after - before < 128 << 20)
        print("UTF8 original bytes=\(file.size), validation=\(checked), endToEnd=\(beginning.duration(to: .now))")
        print(
            "UTF8 peak RSS bytes before=\(before) validated=\(validation) afterExport=\(after) growth=\(after - before)"
        )
    }
    #endif
}
