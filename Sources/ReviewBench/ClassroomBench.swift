import Foundation
import StudyCore
import StudyStore

/// Exercise retrieval on synthetic bilingual passages. Keep the lexical run
/// independent of system embedding availability, network and model settings.
enum ClassroomBench {
    static func run(count: Int) throws {
        guard (1...100_000).contains(count) else {
            throw ContentError("课堂检索基准", "段落数须为 1 至 100000。")
        }
        let passages = (0..<count).map { number in
            StudyPassage(
                text: "观察第 \(number) 组运动。变量越大，斜率越大。"
                    + "The speed for study\(number)end is \(number) metres per second.",
                start: Double(number), end: Double(number + 1))
        }
        var record = ClassroomRecord()
        let document = ClassroomDocument(title: "运动与函数", kind: .transcript, passages: passages)
        record.documents = [document]
        let corpus = StudyCorpus(catalog: try Catalog(files: [:]), classroom: record)
        var durations = [Double]()
        for iteration in 0...30 {
            let target = count - 1 - iteration % count
            let start = DispatchTime.now().uptimeNanoseconds
            let results = try corpus.search("STUDY\(target)END", limit: 12, semantic: false)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            guard results.count == 1, let hit = results.first,
                hit.id == .passage(document: document.id, id: passages[target].id),
                hit.citation.excerpt == passages[target].text
            else { throw ContentError("课堂检索基准", "结果未能准确定位至预期原文。") }
            if iteration == 0 {
                print(String(format: "CLASSROOM passages=%d cold_query_ms=%.2f", count, elapsed))
            } else {
                durations.append(elapsed)
            }
        }
        durations.sort()
        print(String(format: "CLASSROOM warm_query_n=30 p50_ms=%.2f p95_ms=%.2f", durations[14], durations[28]))
    }
}
