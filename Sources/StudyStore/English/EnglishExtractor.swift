import Foundation
import StudyCore

#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

public struct EnglishCandidate: Identifiable, Sendable, Equatable {
    public var word: EnglishWord
    public var frequency: Int
    public var id: UUID { word.id }
    public var isPhrase: Bool { word.term.contains(" ") }

    public init(word: EnglishWord, frequency: Int = 1) {
        self.word = word
        self.frequency = frequency
    }

    /// An explicitly authored vocabulary headword takes precedence over an
    /// ordinary occurrence elsewhere in the lesson, regardless of file order.
    public mutating func merge(_ other: EnglishCandidate) {
        guard word.key == other.word.key else { return }
        frequency += other.frequency
        if word.reviewBlockID == nil, other.word.reviewBlockID != nil {
            var authored = other.word
            authored.include(word)
            word = authored
        } else {
            word.include(other.word)
        }
        if word.sources.count > 8 { word.sources = Array(word.sources.prefix(8)) }
    }
}

/// Tokenization, inflections, local linguistic hints and collocation counts.
/// Each invocation owns its NLTagger. No model or source is sent off device.
public enum EnglishExtractor {
    private struct Token {
        let form: String
        let lemma: String
        let part: EnglishPart
        let span: Range<String.Index>
    }

    private static let ignored = Set(
        """
        a an the i he she it we you they me us them my your his her its our their him what when where why who
        which was am is are were be been being to for of with by as or and not have has had will would if in on
        at out that this those these from so here but how do does did there an into can could just may must
        should also than then about many more some very much no yes all such might shall would each
        i'm it's i'm we're you're they're i've we'll he'll she'll i've you've we'll isn't don't didn't
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let irregular: [String: String] = [
        "am": "be", "is": "be", "are": "be", "were": "be", "was": "be", "been": "be", "being": "be",
        "ran": "run", "gone": "go", "went": "go", "got": "get", "gotten": "get", "saw": "see",
        "seen": "see", "wrote": "write", "written": "write", "spoke": "speak", "spoken": "speak",
        "thought": "think", "brought": "bring", "bought": "buy", "children": "child", "men": "man",
        "women": "woman", "mice": "mouse", "teeth": "tooth", "feet": "foot", "people": "person",
        "had": "have", "has": "have", "made": "make", "gave": "give", "given": "give",
        "knew": "know", "known": "know", "learnt": "learn", "taught": "teach", "took": "take",
        "taken": "take", "came": "come", "found": "find", "felt": "feel", "fell": "fall",
        "left": "leave", "said": "say", "did": "do", "done": "do", "does": "do", "forgot": "forget",
        "forgotten": "forget", "sat": "sit", "kept": "keep", "paid": "pay", "chose": "choose",
        "chosen": "choose", "ate": "eat", "eaten": "eat", "worn": "wear", "wore": "wear",
        "drove": "drive", "driven": "drive", "rode": "ride", "ridden": "ride", "began": "begin",
        "begun": "begin", "built": "build", "held": "hold", "studies": "study", "analyses": "analysis",
        "understood": "understand", "met": "meet", "kinds": "kind",
    ]

    private static let commonBases = Set(
        """
        stop plan put cut get swim come look watch work take put give come want walk talk play travel
        go wait stay leave ask think say see move live drive keep make help open close use discuss enjoy
        turn need call follow start finish discover rain support experience notice try carry prefer save
        dance hope love agree decide like learn build teach tell share break sit stop begin
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A deliberately conservative fallback for an unavailable or uncertain
    /// system tag. Never strip productive endings from every matching token.
    public static func lemma(_ value: String) -> String {
        let form = EnglishText.key(value)
        if form.hasSuffix("'s"), form.count > 3, !ignored.contains(form) { return String(form.dropLast(2)) }
        if let known = irregular[form] { return known }
        if EnglishLexicon.contains(form) || ignored.contains(form) { return form }
        if form.count > 4, form.hasSuffix("ies") || form.hasSuffix("ied") {
            return String(form.dropLast(3)) + "y"
        }
        for ending in ["ing", "ed", "es", "s"] where form.hasSuffix(ending) {
            let base = String(form.dropLast(ending.count))
            guard base.count >= 2 else { continue }
            var guesses = [base, base + "e"]
            if base.last == base.dropLast().last { guesses.append(String(base.dropLast())) }
            if let match = guesses.first(where: { EnglishLexicon.contains($0) || commonBases.contains($0) }) {
                return match
            }
        }
        if form.count > 4, ["ches", "shes", "sses", "xes", "zes"].contains(where: { form.hasSuffix($0) }) {
            return String(form.dropLast(2))
        }
        if form.count > 3, form.hasSuffix("s"),
            !["us", "is", "ss", "ous", "ics", "as", "news"].contains(where: { form.hasSuffix($0) })
        {
            return String(form.dropLast())
        }
        return form
    }

    public static func extract(
        from text: String, source: EnglishSource? = nil, includeCommon: Bool = false, limit: Int = 500
    ) throws -> [EnglishCandidate] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        try EnglishText.check(text, "待提取资料", limit: 32 << 20)
        var parser = try Parser(source: source, includeCommon: includeCommon, limit: min(5_000, limit))
        try collect(text, in: &parser)
        return parser.ranked()
    }

    /// Keep paragraph or time-cue identity while sharing one tagger and one
    /// phrase-frequency index across the whole recording or document.
    public static func extract(
        from document: ClassroomDocument, includeCommon: Bool = false, limit: Int = 1_000
    ) throws -> [EnglishCandidate] {
        try document.validate()
        guard limit > 0 else { return [] }
        var parser = try Parser(source: nil, includeCommon: includeCommon, limit: min(5_000, limit))
        for passage in document.passages {
            parser.source = .init(
                courseID: document.courseID, lessonID: document.lessonID, blockID: document.sourceBlockID,
                documentID: document.id, documentPassageID: passage.id, date: document.created)
            try collect(passage.text, in: &parser)
        }
        return parser.ranked()
    }

    public static func extract(
        from track: EnglishTrack, includeCommon: Bool = false, limit: Int = 1_000
    ) throws -> [EnglishCandidate] {
        guard limit > 0 else { return [] }
        var parser = try Parser(source: nil, includeCommon: includeCommon, limit: min(5_000, limit))
        for cue in track.cues where !cue.text.isEmpty {
            try cue.check(duration: track.duration)
            parser.source = .init(documentID: track.documentID, cueID: cue.id, date: track.date)
            try collect(cue.text, in: &parser)
        }
        return parser.ranked()
    }

    private static func collect(_ text: String, in parser: inout Parser) throws {
        var line = ""
        var symbols = 0
        for symbol in text {
            if symbols.isMultiple(of: 1024) { try Task.checkCancellation() }
            if symbol.isNewline || ".?!。！？；;".contains(symbol) || (symbols > 680 && symbol.isWhitespace)
                || symbols > 1_024
            {
                if !symbol.isNewline { line.append(symbol) }
                try parser.collect(line)
                line.removeAll(keepingCapacity: true)
                symbols = 0
            } else {
                line.append(symbol)
                symbols += 1
            }
        }
        try parser.collect(line)
    }

    private struct Parser {
        var source: EnglishSource?
        let includeCommon: Bool
        let limit: Int
        let pattern: NSRegularExpression
        #if canImport(NaturalLanguage)
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        #endif
        var found = [String: EnglishCandidate]()
        var firstPhrases = Set<String>()

        init(source: EnglishSource?, includeCommon: Bool, limit: Int) throws {
            self.source = source
            self.includeCommon = includeCommon
            self.limit = limit
            pattern = try NSRegularExpression(pattern: #"[A-Za-z]+(?:[’'‑-][A-Za-z]+)*"#)
        }

        func tokens(_ line: String) -> [Token] {
            let matches = pattern.matches(in: line, range: NSRange(line.startIndex..., in: line))
            guard !matches.isEmpty else { return [] }
            #if canImport(NaturalLanguage)
            tagger.string = line
            tagger.setLanguage(.english, range: line.startIndex..<line.endIndex)
            #endif
            return matches.compactMap { match in
                guard let range = Range(match.range, in: line), match.range.length <= 100 else { return nil }
                let form = EnglishText.key(String(line[range]))
                var root = EnglishExtractor.lemma(form)
                var part = EnglishLexicon.part(root)
                #if canImport(NaturalLanguage)
                let tag = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lexicalClass).0
                if let tag, let speech = Self.part(tag) { part = speech }
                if let tagLemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue,
                    !form.contains("-"), !form.contains("'"), irregular[form] == nil,
                    tagLemma.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
                    (2...100).contains(tagLemma.utf8.count), tagLemma.lowercased() != form
                {
                    root = tagLemma.lowercased()
                }
                #endif
                if part == .unknown {
                    if form.hasSuffix("ly"), form.count > 4 {
                        part = .adverb
                    } else if form.hasSuffix("tion") || form.hasSuffix("ness") {
                        part = .noun
                    } else if form.hasSuffix("ing") || form.hasSuffix("ed") {
                        part = .verb
                    } else if form.hasSuffix("ful") || form.hasSuffix("ous") {
                        part = .adjective
                    }
                }
                return Token(form: form, lemma: root, part: part, span: range)
            }
        }

        #if canImport(NaturalLanguage)
        static func part(_ tag: NLTag) -> EnglishPart? {
            switch tag {
            case .noun: .noun
            case .verb: .verb
            case .adjective: .adjective
            case .adverb: .adverb
            case .pronoun: .pronoun
            case .determiner: .determiner
            case .preposition: .preposition
            case .conjunction: .conjunction
            case .interjection: .interjection
            default: nil
            }
        }
        #endif

        mutating func collect(_ line: String) throws {
            let sentence = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return }
            let words = tokens(sentence)
            for (index, token) in words.enumerated() {
                if token.form.count > 1, includeCommon || !ignored.contains(token.lemma) {
                    add(token.lemma, token.form, token.part, sentence)
                }
                let start = token.span.lowerBound
                var prior = token.span.upperBound
                var hasCommon = ignored.contains(token.form)
                let knownStart = EnglishLexicon.phraseStarters.contains(token.lemma)
                for j in (index + 1)..<min(words.count, index + (knownStart ? 4 : 3)) {
                    let other = words[j]
                    let gap = sentence[prior..<other.span.lowerBound]
                    guard !gap.isEmpty, gap.allSatisfy(\.isWhitespace) else { break }
                    prior = other.span.upperBound
                    hasCommon = hasCommon || ignored.contains(other.form)
                    let phrase = EnglishText.key(String(sentence[start..<prior]))
                    guard phrase.utf8.count <= 120 else { break }
                    if knownStart {
                        let base = ([token.lemma] + words[(index + 1)...j].map(\.form)).joined(separator: " ")
                        if EnglishLexicon.contains(base) { add(base, phrase, .phrase, sentence); continue }
                    }
                    guard !hasCommon, j - index <= 2, !EnglishLexicon.contains(phrase),
                        token.form.count >= 2, other.form.count >= 2
                    else { continue }
                    if firstPhrases.contains(phrase) {
                        add(phrase, phrase, .phrase, sentence, firstCount: 2)
                    } else if firstPhrases.count < 24_000 {
                        firstPhrases.insert(phrase)
                    }
                }
            }
        }

        mutating func add(
            _ key: String, _ form: String, _ part: EnglishPart, _ sentence: String, firstCount: Int = 1
        ) {
            if found[key] != nil {
                found[key]?.frequency += 1
                if key != form, found[key]?.word.forms.contains(form) == false {
                    found[key]?.word.forms.append(form)
                }
                if var origin = source, (found[key]?.word.sources.count ?? 0) < 8 {
                    origin.quote = sentence
                    if found[key]?.word.sources.contains(where: { $0.sameContext(as: origin) }) == false {
                        origin.id = UUID()
                        found[key]?.word.sources.append(origin)
                    }
                }
                return
            }
            guard found.count < max(2_048, limit * 4) else { return }
            var word = EnglishWord(term: key, example: sentence, part: part, date: source?.date ?? .now)
            if form != key { word.forms = [form] }
            var origin = source ?? EnglishSource()
            origin.id = UUID()
            origin.quote = sentence
            word.sources = [origin]
            found[key] = EnglishCandidate(word: word, frequency: firstCount)
        }

        func ranked() -> [EnglishCandidate] {
            // Stable order even when two words have the same count. Known
            // phrases remain visible instead of being lost among common words.
            let selected = found.values.sorted {
                if $0.frequency != $1.frequency { return $0.frequency > $1.frequency }
                let left = $0.word.term, right = $1.word.term
                let phraseA = $0.isPhrase && EnglishLexicon.contains(left)
                let phraseB = $1.isPhrase && EnglishLexicon.contains(right)
                if phraseA != phraseB { return phraseA }
                return left < right
            }
            return selected.prefix(limit).map {
                EnglishCandidate(word: EnglishLexicon.enrich($0.word), frequency: $0.frequency)
            }
        }
    }
}
