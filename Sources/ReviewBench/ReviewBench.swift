import Foundation
import StudyAtlas
import StudyCore
import StudyStore

@main struct ReviewBench {
    struct Sample {
        let title: String
        let count: Int
        let words: Int

        func make(at root: URL) throws -> (URL, UUID) {
            func directory(_ name: String, _ parent: URL) throws -> URL {
                let url = parent.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Header(title: name).encoded().write(to: url.appendingPathComponent("review.json"))
                return url
            }
            let course = try directory(title, root)
            var unit = course
            var last = root
            var block = UUID()
            for i in 1...count {
                if (i - 1).isMultiple(of: 50) { unit = try directory("Unit \(i)", course) }
                let lesson = try directory("第 \(i) 课", unit)
                let blocks: [(UUID, String)] = (1...words).map { j in
                    (
                        UUID(),
                        "**词汇** \(i) - \(j) · study\(i)word\(j)o · \(String(repeating: "日常学习中英混排。 ", count: 10)) $x^2+1=0$"
                    )
                }
                let module = try Markdown.make(header: Header(title: "课程笔记"), blocks: blocks)
                last = lesson.appendingPathComponent("课堂笔记.md")
                block = blocks[words - 1].0
                try Data(module.utf8).write(to: last)
            }
            return (last, block)
        }
    }

    static func ms(_ start: UInt64) -> String {
        String(format: "%.2f", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "classroom" {
            let count = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 6000
            try ClassroomBench.run(count: count)
            return
        }
        if CommandLine.arguments.dropFirst().first == "learning" {
            let terms = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 10000
            let attempts = Int(CommandLine.arguments.dropFirst(3).first ?? "") ?? 30000
            try await LearningBench.run(words: terms, attempts: attempts)
            return
        }
        let count = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 1000
        let words = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 20
        guard (1...10000).contains(count), (1...400).contains(words), count * words <= 150000 else {
            throw ContentError("", "规模须在 1 至 10000 课，每课 1 至 400 块，最多 150000 块")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Bench-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("content")
        let fixture = Sample(title: "压力测试", count: count, words: words)
        let (last, id) = try fixture.make(at: root)
        print("BENCH lessons=\(count) blocks=\(count * words) processors=\(ProcessInfo.processInfo.processorCount)")
        let library = Library(root: root, home: dir.appendingPathComponent("private"))
        var start = DispatchTime.now().uptimeNanoseconds
        let snapshot = try await library.scan()
        print("BENCH first_scan_ms=\(ms(start)) modules=\(snapshot.catalog.parsedCount)")
        var samples = [Double]()
        for i in 1...30 {
            let term = "study\(max(1, count - i + 1))word\(words)o"
            start = DispatchTime.now().uptimeNanoseconds
            let hits = snapshot.index.search(term)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            precondition(hits.count == 1 && (i > 1 || hits.first?.id == id))
        }
        samples.sort()
        print(String(format: "BENCH search_median_ms=%.2f search_p95_ms=%.2f", samples[14], samples[28]))
        let original = try Data(contentsOf: last)
        var revisedTimes = [Double]()
        var unchangedTimes = [Double]()
        var incremental = snapshot
        for i in 1...5 {
            let needle = "needle-after-update-\(i)"
            let updated = original + Data("\n更新 \(needle)\n".utf8)
            try updated.write(to: last, options: .atomic)
            start = DispatchTime.now().uptimeNanoseconds
            incremental = try await library.scan()
            revisedTimes.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            precondition(incremental.catalog.parsedCount == 1 && incremental.index.updatedCount == 1)
            precondition(incremental.index.search(needle).first?.id == id)
            start = DispatchTime.now().uptimeNanoseconds
            let repeated = try await library.scan()
            unchangedTimes.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            precondition(repeated.generation == incremental.generation)
            precondition(repeated.catalog.parsedCount == 0 && repeated.index.updatedCount == 0)
        }
        print(
            String(
                format: "BENCH incremental_scan_ms=%.2f unchanged_scan_ms=%.2f repetitions=5 parsed=1 indexed=1",
                revisedTimes.sorted()[2], unchangedTimes.sorted()[2]))
        start = DispatchTime.now().uptimeNanoseconds
        let targets = incremental.index.firstMatchingBlocks("学习")
        print("BENCH atlas_content_search_ms=\(ms(start)) matching_documents=\(targets.count)")
        precondition(targets.count == count)
        try AtlasBench.run(snapshot: incremental)
        var usage = rusage()
        #if os(Linux)
        _ = getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        let peak = usage.ru_maxrss / 1024
        #else
        _ = getrusage(RUSAGE_SELF, &usage)
        let peak = usage.ru_maxrss / 1048576
        #endif
        print("BENCH max_rss_mib=\(peak)")
    }
}
