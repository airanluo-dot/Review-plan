import Foundation
import StudyCore
import StudyStore

/// Synthetic data only. Exercises the production journal, cold load, repeated
/// queries and append path. Logs aggregate sizes/timings, never record text.
enum LearningBench {
    static func run(words: Int, attempts: Int) async throws {
        guard (1...100_000).contains(words), (1...500_000).contains(attempts) else {
            throw ContentError("学习基准", "词条数须为 1 至 100000，练习次数须为 1 至 500000。")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Learning-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Course")
        let home = folder.appendingPathComponent("Private")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let first = Library(root: root, home: home)
        let empty = try await first.scan()
        let startDate = Date(timeIntervalSince1970: 1_750_000_000)
        var records = empty.learning
        records.english.words.reserveCapacity(words)
        for number in 0..<words {
            var word = EnglishWord(
                term: "word\(number)end", meaning: "释义 \(number)", example: "Example sentence \(number).",
                date: startDate)
            word.sources = [EnglishSource(date: startDate, quote: word.example)]
            records.english.words.append(word)
        }
        func attempt(_ number: Int) -> EnglishAttempt {
            let correct = !number.isMultiple(of: 5)
            return EnglishAttempt(
                wordID: records.english.words[number % words].id,
                date: startDate.addingTimeInterval(Double(60 * number)), mode: .dictation,
                correct: correct, duration: 3, feedback: correct ? .good : .again)
        }
        records.english.attempts = (0..<attempts).map(attempt)
        let flat = try JSONEncoder().encode(records.english)
        print("LEARNING words=\(words) attempts=\(attempts) inline_bytes=\(flat.count)")
        var start = DispatchTime.now().uptimeNanoseconds
        let saved = try await first.saveLearning(records, from: empty, title: "合成记录")
        print("LEARNING initial_commit_ms=\(ReviewBench.ms(start))")
        let library = Library(root: root, home: home)
        start = DispatchTime.now().uptimeNanoseconds
        var loaded = try await library.scan()
        print("LEARNING reopen_ms=\(ReviewBench.ms(start))")
        guard saved.learning == loaded.learning, loaded.learningIssue == nil else { throw Failure.integrity }
        let cache = LearningSearchCache()
        var searchSample = [Double]()
        for number in 0..<31 {
            let word = records.english.words[(words - 1) - number % words]
            start = DispatchTime.now().uptimeNanoseconds
            let hits = try await cache.search(word.term.uppercased(), in: loaded, personal: loaded.personal)
            if number == 0 {
                print("LEARNING build_and_search_ms=\(ReviewBench.ms(start))")
            } else {
                searchSample.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            guard hits.first?.id == word.id else { throw Failure.search }
        }
        searchSample.sort()
        print(
            String(format: "LEARNING warm_query_n=30 p50_ms=%.2f p95_ms=%.2f", searchSample[14], searchSample[28]))
        start = DispatchTime.now().uptimeNanoseconds
        let memory = try records.english.memory(personal: loaded.personal)
        let analysis = try EnglishStatistics(
            words: records.english.words, attempts: records.english.attempts, memory: memory,
            now: startDate.addingTimeInterval(Double(60 * attempts)))
        print("LEARNING projection_and_statistics_ms=\(ReviewBench.ms(start))")
        guard analysis.total.attempts == attempts, memory.count == min(attempts, words) else {
            throw Failure.integrity
        }
        let study = home.appendingPathComponent("learning")
        let before = try fileVersions(in: study)
        var durations = [Double]()
        for number in attempts..<(attempts + 7) {
            let item = records.english.words[number % words]
            let event = attempt(number)
            start = DispatchTime.now().uptimeNanoseconds
            try records.english.record(event, for: item)
            loaded = try await library.saveLearning(records, from: loaded, title: "合成答题")
            durations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            guard loaded.learning.english.attempts.last == event else { throw Failure.integrity }
        }
        let after = try fileVersions(in: study)
        let changed = after.filter { before[$0.key] != $0.value }
        guard changed.keys.allSatisfy({ $0 == "index.json" || $0.hasPrefix("english-attempts/") }),
            changed.count >= 2, changed.count <= 3
        else { throw Failure.writes }
        durations.sort()
        print(String(format: "LEARNING append_n=7 p50_ms=%.2f max_ms=%.2f", durations[3], durations[6]))
        print(
            "LEARNING changed_files=\(changed.count) changed_payload_bytes=\(changed.values.reduce(0) { $0 + $1.size })"
        )
        // A correction at the far end of a large vocabulary should not
        // rewrite all words, exercise history, or the shared English file.
        records.english.words[words - 1].meaning += "（订正）"
        start = DispatchTime.now().uptimeNanoseconds
        loaded = try await library.saveLearning(records, from: loaded, title: "合成订正")
        let elapsed = ReviewBench.ms(start)
        let revised = try fileVersions(in: study).filter { after[$0.key] != $0.value }
        let tail = words <= 256 ? "english.json" : "english-words/\((words - 257) / 256).json"
        guard Set(revised.keys) == ["index.json", tail],
            loaded.learning.english.words.last == records.english.words.last
        else { throw Failure.writes }
        print(
            "LEARNING edit_word_ms=\(elapsed) changed_files=\(revised.count) "
                + "changed_payload_bytes=\(revised.values.reduce(0) { $0 + $1.size })"
        )
        let final = try await Library(root: root, home: home).scan()
        guard final.learning == records, final.catalog.lessons.isEmpty else { throw Failure.integrity }
    }

    private struct FileVersion: Equatable {
        let size: Int
        let inode: UInt64
    }

    private static func fileVersions(in directory: URL) throws -> [String: FileVersion] {
        let files = FileManager.default
        var result = [String: FileVersion]()
        for relative in try files.subpathsOfDirectory(atPath: directory.path) where relative.hasSuffix(".json") {
            let info = try files.attributesOfItem(atPath: directory.appendingPathComponent(relative).path)
            guard let size = info[.size] as? NSNumber, let inode = info[.systemFileNumber] as? NSNumber else {
                throw Failure.integrity
            }
            result[relative] = .init(size: size.intValue, inode: inode.uint64Value)
        }
        return result
    }

    private enum Failure: Error { case integrity, search, writes }
}
