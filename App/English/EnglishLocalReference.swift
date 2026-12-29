import CoreServices
import Foundation
import NaturalLanguage
import StudyStore
import SwiftUI

/// Requested by the learner for a single headword. No remote dictionary,
/// asset download, raw dictionary export or persistent embedding cache.
private actor EnglishReferenceLookup {
    struct Result: Sendable {
        let definition: String?
        let related: [String]
    }

    func lookup(_ value: String) throws -> Result {
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let definition: String?
        let range = CFRange(location: 0, length: term.utf16.count)
        if let entry = DCSCopyTextDefinition(nil, term as CFString, range) {
            definition = entry.takeRetainedValue() as String
        } else {
            definition = nil
        }
        try Task.checkCancellation()
        let key = EnglishText.key(term)
        guard !key.contains(" "), let model = NLEmbedding.wordEmbedding(for: .english), model.contains(key)
        else { return Result(definition: definition, related: []) }
        let matches = model.neighbors(for: key, maximumCount: 12, distanceType: .cosine)
        let suggestions = EnglishText.unique(matches.map(\.0)).filter {
            EnglishText.key($0) != key && $0.utf8.count <= 100 && $0.contains(where: { $0.isASCII && $0.isLetter })
        }
        return Result(definition: definition, related: Array(suggestions.prefix(8)))
    }
}

struct EnglishLocalReference: View {
    let session: Session
    let word: EnglishWord
    @State private var result: EnglishReferenceLookup.Result?
    @State private var selection = Set<String>()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(word.term).font(.title2.bold())
            if let result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Mac 词典").font(.headline)
                        if let definition = result.definition, !definition.isEmpty {
                            Text(definition).textSelection(.enabled).lineSpacing(3)
                        } else {
                            Text("本机词典中未查到释义。可在词条中手动补充。").foregroundStyle(.secondary)
                        }
                        if !result.related.isEmpty {
                            Divider()
                            Text("相关词建议").font(.headline)
                            Text("本机语言模型给出语义相近的词，也可能包含反义词。请核对后再关联。")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(result.related, id: \.self) { term in
                                Toggle(
                                    term,
                                    isOn: Binding(
                                        get: { selection.contains(term) },
                                        set: { if $0 { selection.insert(term) } else { selection.remove(term) } }))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if !result.related.isEmpty {
                    Button("加入词库并关联所选词", action: save).disabled(selection.isEmpty || session.busy != nil)
                }
            } else {
                ProgressView("正在查询本机词典…").controlSize(.small)
            }
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(16).frame(width: 370, height: 405)
            .task(id: word.id) {
                let entry = try? await EnglishReferenceLookup().lookup(word.term)
                if !Task.isCancelled { result = entry }
            }
    }

    private func save() {
        let candidates = selection.sorted().map { EnglishLexicon.enrich(EnglishWord(term: $0)) }
        session.updateLearning(
            "关联词汇",
            { records in
                guard let i = records.english.words.firstIndex(of: word) else { throw EnglishRecord.stale }
                let ids = try records.english.importWords(candidates)
                let linked = Set(word.related)
                records.english.words[i].related += ids.filter { $0 != word.id && !linked.contains($0) }
            }, onSaved: { dismiss() })
    }
}
