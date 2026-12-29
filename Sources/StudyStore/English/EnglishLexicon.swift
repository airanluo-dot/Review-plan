import Foundation

/// A compact, entirely local teaching glossary. Unlisted meanings and
/// pronunciations stay blank. Suggestions are always editable before practice.
public enum EnglishLexicon {
    private struct Entry: Sendable {
        let part: EnglishPart
        let meaning: String
        let phonetic: String
        let family: String
        let synonyms: String
        let antonyms: String
        let usage: String

        init(
            _ part: EnglishPart, _ meaning: String, _ phonetic: String = "", family: String = "",
            synonyms: String = "", antonyms: String = "", usage: String = ""
        ) {
            self.part = part
            self.meaning = meaning
            self.phonetic = phonetic
            self.family = family
            self.synonyms = synonyms
            self.antonyms = antonyms
            self.usage = usage
        }
    }

    private static let entries: [String: Entry] = [
        "accept": .init(
            .verb, "接受", "/əkˈsept/", family: "acceptance,acceptable", antonyms: "reject", usage: "accept an offer"),
        "accurate": .init(
            .adjective, "准确的", "/ˈækjərət/", family: "accuracy,accurately", synonyms: "precise",
            antonyms: "inaccurate", usage: "accurate data"),
        "achieve": .init(
            .verb, "达成", "/əˈtʃiːv/", family: "achievement", synonyms: "accomplish", usage: "achieve a goal"),
        "adapt": .init(
            .verb, "适应，改编", "/əˈdæpt/", family: "adaptation,adaptable", synonyms: "adjust", usage: "adapt to change"
        ),
        "advantage": .init(
            .noun, "优势", "/ədˈvɑːntɪdʒ/", family: "advantageous", synonyms: "benefit", antonyms: "disadvantage",
            usage: "take advantage of"),
        "analyse": .init(
            .verb, "分析", "/ˈænəlaɪz/", family: "analysis,analytical", synonyms: "analyze,examine",
            usage: "analyse the results"),
        "analyze": .init(
            .verb, "分析", "/ˈænəlaɪz/", family: "analysis,analytical", synonyms: "analyse,examine",
            usage: "analyze data"),
        "analysis": .init(
            .noun, "分析", "/əˈnæləsɪs/", family: "analyze,analyse,analytical", usage: "in-depth analysis"),
        "answer": .init(.noun, "答案，回答", "/ˈɑːnsə/", synonyms: "response,reply", usage: "the correct answer"),
        "apply": .init(
            .verb, "应用，申请", "/əˈplaɪ/", family: "application,applicant", usage: "apply for a course,apply a rule"),
        "argument": .init(.noun, "论点，争论", "/ˈɑːɡjəmənt/", family: "argue", usage: "support an argument"),
        "article": .init(.noun, "文章，冠词", "/ˈɑːtɪkəl/", usage: "a journal article"),
        "assignment": .init(
            .noun, "作业，任务", "/əˈsaɪnmənt/", family: "assign", synonyms: "task", usage: "submit an assignment"),
        "available": .init(.adjective, "可用的，有空的", "/əˈveɪləbəl/", family: "availability", antonyms: "unavailable"),
        "avoid": .init(.verb, "避免", "/əˈvɔɪd/", family: "avoidance,avoidable", usage: "avoid doing something"),
        "benefit": .init(
            .noun, "益处", "/ˈbenɪfɪt/", family: "beneficial", synonyms: "advantage", usage: "a long-term benefit"),
        "book": .init(.noun, "书籍", "/bʊk/", usage: "borrow a book"),
        "build": .init(
            .verb, "建立，建造", "/bɪld/", family: "builder,building", synonyms: "construct", antonyms: "destroy",
            usage: "build confidence"),
        "canal": .init(.noun, "运河", "/kəˈnæl/", usage: "a narrow canal"),
        "cause": .init(.noun, "原因，起因", "/kɔːz/", usage: "cause and effect"),
        "change": .init(
            .verb, "改变", "/tʃeɪndʒ/", family: "changeable", synonyms: "alter", usage: "change direction"),
        "choose": .init(.verb, "选择", "/tʃuːz/", family: "choice", synonyms: "select"),
        "clear": .init(
            .adjective, "清楚的", "/klɪə/", family: "clearly,clarity", antonyms: "unclear",
            usage: "a clear explanation"),
        "common": .init(
            .adjective, "常见的，共同的", "/ˈkɒmən/", family: "commonly", antonyms: "rare,uncommon",
            usage: "a common mistake"),
        "communicate": .init(
            .verb, "沟通", "/kəˈmjuːnɪkeɪt/", family: "communication,communicative", usage: "communicate with"),
        "commute": .init(.verb, "通勤", "/kəˈmjuːt/", family: "commuter", usage: "commute to work,commute by tram"),
        "compare": .init(.verb, "比较", "/kəmˈpeə/", family: "comparison,comparable", usage: "compare A with B"),
        "concept": .init(.noun, "概念", "/ˈkɒnsept/", family: "conceptual", synonyms: "idea", usage: "a key concept"),
        "conclude": .init(.verb, "得出结论", "/kənˈkluːd/", family: "conclusion,conclusive"),
        "confident": .init(
            .adjective, "有信心的", "/ˈkɒnfɪdənt/", family: "confidence,confidently", antonyms: "insecure"),
        "connect": .init(.verb, "连接", "/kəˈnekt/", family: "connection", antonyms: "disconnect"),
        "consider": .init(.verb, "考虑", "/kənˈsɪdə/", family: "consideration", usage: "consider doing something"),
        "contrast": .init(.noun, "对比", "/ˈkɒntrɑːst/", usage: "in contrast to"),
        "cost": .init(.noun, "费用，代价", "/kɒst/", usage: "the cost of living"),
        "course": .init(.noun, "课程", "/kɔːs/", usage: "take a course"),
        "create": .init(.verb, "创造", "/kriˈeɪt/", family: "creative,creation,creativity", synonyms: "produce"),
        "decrease": .init(.verb, "减少", "/dɪˈkriːs/", synonyms: "decline", antonyms: "increase"),
        "define": .init(.verb, "定义", "/dɪˈfaɪn/", family: "definition", usage: "define a term"),
        "describe": .init(.verb, "描述", "/dɪˈskraɪb/", family: "description,descriptive", usage: "describe a trend"),
        "develop": .init(.verb, "发展，培养", "/dɪˈveləp/", family: "development,developer", usage: "develop a skill"),
        "different": .init(
            .adjective, "不同的", "/ˈdɪfrənt/", family: "differ,difference", antonyms: "similar",
            usage: "different from"),
        "difficult": .init(
            .adjective, "困难的", "/ˈdɪfɪkəlt/", family: "difficulty", synonyms: "hard", antonyms: "easy"),
        "early": .init(.adverb, "早，提早", "/ˈɜːli/", antonyms: "late"),
        "easy": .init(
            .adjective, "容易的", "/ˈiːzi/", family: "easily", synonyms: "simple", antonyms: "difficult,hard"),
        "education": .init(.noun, "教育", "/ˌedʒuˈkeɪʃən/", family: "educate,educational", usage: "higher education"),
        "effect": .init(.noun, "效果，影响", "/ɪˈfekt/", family: "effective,effectively", usage: "have an effect on"),
        "efficient": .init(
            .adjective, "高效的", "/ɪˈfɪʃənt/", family: "efficiency,efficiently", antonyms: "inefficient"),
        "environment": .init(
            .noun, "环境", "/ɪnˈvaɪrənmənt/", family: "environmental", usage: "protect the environment"),
        "evaluate": .init(.verb, "评估", "/ɪˈvæljueɪt/", family: "evaluation", synonyms: "assess"),
        "evidence": .init(.noun, "证据", "/ˈevɪdəns/", usage: "provide evidence"),
        "example": .init(.noun, "例子", "/ɪɡˈzɑːmpəl/", usage: "give an example"),
        "exercise": .init(.noun, "练习，锻炼", "/ˈeksəsaɪz/", usage: "do an exercise"),
        "expand": .init(
            .verb, "扩大，扩充", "/ɪkˈspænd/", family: "expansion", antonyms: "shrink", usage: "expand your vocabulary"),
        "explain": .init(.verb, "解释", "/ɪkˈspleɪn/", family: "explanation", synonyms: "clarify"),
        "fail": .init(.verb, "失败，未通过", "/feɪl/", family: "failure", antonyms: "succeed,pass"),
        "focus": .init(.verb, "集中注意力", "/ˈfəʊkəs/", usage: "focus on"),
        "forget": .init(.verb, "忘记", "/fəˈɡet/", family: "forgetful", antonyms: "remember"),
        "frequent": .init(
            .adjective, "频繁的", "/ˈfriːkwənt/", family: "frequency,frequently", antonyms: "rare,infrequent"),
        "happy": .init(
            .adjective, "快乐的", "/ˈhæpi/", family: "happiness,unhappy", synonyms: "glad", antonyms: "sad,unhappy"),
        "important": .init(
            .adjective, "重要的", "/ɪmˈpɔːtənt/", family: "importance", synonyms: "significant",
            antonyms: "unimportant"),
        "improve": .init(
            .verb, "改善，提高", "/ɪmˈpruːv/", family: "improvement", synonyms: "enhance", usage: "improve pronunciation"
        ),
        "increase": .init(.verb, "增加", "/ɪnˈkriːs/", synonyms: "grow", antonyms: "decrease"),
        "information": .init(
            .noun, "信息", "/ˌɪnfəˈmeɪʃən/", family: "inform,informative", usage: "a piece of information"),
        "knowledge": .init(.noun, "知识", "/ˈnɒlɪdʒ/", family: "know,knowledgeable", usage: "gain knowledge"),
        "learn": .init(.verb, "学习", "/lɜːn/", family: "learner,learning", usage: "learn from mistakes"),
        "leave": .init(.verb, "离开", "/liːv/", antonyms: "arrive", usage: "leave early"),
        "library": .init(.noun, "图书馆", "/ˈlaɪbrəri/", family: "librarian"),
        "listen": .init(.verb, "听", "/ˈlɪsən/", family: "listener,listening", usage: "listen to"),
        "method": .init(.noun, "方法", "/ˈmeθəd/", family: "methodology", synonyms: "approach"),
        "mistake": .init(.noun, "错误", "/mɪˈsteɪk/", synonyms: "error", usage: "make a mistake"),
        "observe": .init(.verb, "观察", "/əbˈzɜːv/", family: "observation,observer"),
        "opportunity": .init(.noun, "机会", "/ˌɒpəˈtjuːnəti/", synonyms: "chance"),
        "practice": .init(.noun, "练习，实践", "/ˈpræktɪs/", usage: "put into practice"),
        "predict": .init(.verb, "预测", "/prɪˈdɪkt/", family: "prediction,predictable", synonyms: "forecast"),
        "prepare": .init(.verb, "准备", "/prɪˈpeə/", family: "preparation", usage: "prepare for an exam"),
        "progress": .init(.noun, "进步，进展", "/ˈprəʊɡres/", usage: "make progress"),
        "question": .init(.noun, "问题", "/ˈkwestʃən/", usage: "ask a question"),
        "read": .init(.verb, "阅读", "/riːd/", family: "reader,reading", usage: "read aloud"),
        "reduce": .init(.verb, "减少", "/rɪˈdjuːs/", family: "reduction", antonyms: "increase"),
        "remember": .init(.verb, "记住", "/rɪˈmembə/", synonyms: "recall", antonyms: "forget"),
        "repeat": .init(.verb, "重复", "/rɪˈpiːt/", family: "repetition,repetitive"),
        "research": .init(.noun, "研究", "/rɪˈsɜːtʃ/", family: "researcher", usage: "conduct research"),
        "result": .init(.noun, "结果", "/rɪˈzʌlt/", synonyms: "outcome", usage: "as a result"),
        "review": .init(.verb, "复习，回顾", "/rɪˈvjuː/", family: "reviewer", usage: "review notes"),
        "run": .init(.verb, "跑，运行", "/rʌn/", family: "runner,running", usage: "run a test"),
        "school": .init(.noun, "学校", "/skuːl/", usage: "go to school"),
        "similar": .init(.adjective, "相似的", "/ˈsɪmələ/", family: "similarity", antonyms: "different"),
        "solution": .init(.noun, "解决方案", "/səˈluːʃən/", family: "solve", usage: "a solution to"),
        "speak": .init(.verb, "说话", "/spiːk/", family: "speaker,speaking", usage: "speak clearly"),
        "student": .init(.noun, "学生", "/ˈstjuːdənt/"),
        "study": .init(.verb, "学习，研究", "/ˈstʌdi/", usage: "study for an exam"),
        "succeed": .init(.verb, "成功", "/səkˈsiːd/", family: "success,successful", antonyms: "fail"),
        "support": .init(.verb, "支持", "/səˈpɔːt/", family: "supporter", usage: "support a claim"),
        "teach": .init(.verb, "教", "/tiːtʃ/", family: "teacher,teaching"),
        "test": .init(.noun, "测试", "/test/", usage: "take a test"),
        "topic": .init(.noun, "主题", "/ˈtɒpɪk/", synonyms: "subject"),
        "tram": .init(.noun, "有轨电车", "/træm/", usage: "by tram"),
        "transport": .init(.noun, "交通，运输", "/ˈtrænspɔːt/", family: "transportation", usage: "public transport"),
        "understand": .init(.verb, "理解", "/ˌʌndəˈstænd/", family: "understanding", synonyms: "comprehend"),
        "use": .init(.verb, "使用", "/juːz/", family: "useful,useless,usage"),
        "vocabulary": .init(.noun, "词汇", "/vəˈkæbjələri/", usage: "expand your vocabulary"),
        "weekday": .init(.noun, "工作日", "/ˈwiːkdeɪ/"),
        "write": .init(.verb, "写作", "/raɪt/", family: "writer,writing", usage: "write an essay"),
        "as a result": .init(.phrase, "因此"),
        "as soon as": .init(.phrase, "一……就……"),
        "carry out": .init(.phrase, "实施，执行"),
        "come up with": .init(.phrase, "提出，想出"),
        "depend on": .init(.phrase, "取决于，依靠"),
        "due to": .init(.phrase, "由于"),
        "figure out": .init(.phrase, "弄懂，想明白"),
        "find out": .init(.phrase, "查明"),
        "focus on": .init(.phrase, "专注于"),
        "for example": .init(.phrase, "例如"),
        "give up": .init(.phrase, "放弃"),
        "in addition": .init(.phrase, "此外"),
        "in fact": .init(.phrase, "事实上"),
        "in order to": .init(.phrase, "为了"),
        "in terms of": .init(.phrase, "就……而言"),
        "look after": .init(.phrase, "照料"),
        "look for": .init(.phrase, "寻找"),
        "look forward to": .init(.phrase, "期待"),
        "look up": .init(.phrase, "查阅"),
        "make progress": .init(.phrase, "取得进步"),
        "on the other hand": .init(.phrase, "另一方面"),
        "pay attention to": .init(.phrase, "注意"),
        "public transport": .init(.phrase, "公共交通"),
        "put off": .init(.phrase, "推迟"),
        "rely on": .init(.phrase, "依靠"),
        "rush hour": .init(.phrase, "交通高峰期", "/ˈrʌʃ aʊə/", usage: "during rush hour"),
        "take advantage of": .init(.phrase, "利用"),
        "take care of": .init(.phrase, "照料，处理"),
        "take part in": .init(.phrase, "参加"),
        "work out": .init(.phrase, "解决，锻炼"),
    ]

    private static let morphology: [String: (String, String, String)] = [
        "analysis": ("ana", "lys", "is"), "careful": ("", "care", "ful"),
        "communication": ("", "communicat", "ion"), "education": ("", "educat", "ion"),
        "happiness": ("", "happi", "ness"), "improvement": ("", "improve", "ment"),
        "international": ("inter", "nation", "al"), "misunderstand": ("mis", "understand", ""),
        "predict": ("pre", "dict", ""), "prediction": ("pre", "dict", "ion"),
        "predictable": ("pre", "dict", "able"), "rebuild": ("re", "build", ""),
        "review": ("re", "view", ""), "rewrite": ("re", "write", ""),
        "teacher": ("", "teach", "er"), "transport": ("trans", "port", ""),
        "transportation": ("trans", "port", "ation"), "unhappy": ("un", "happy", ""),
        "unhappiness": ("un", "happi", "ness"), "useful": ("", "use", "ful"),
        "useless": ("", "use", "less"), "writer": ("", "writ", "er"),
    ]

    static func contains(_ term: String) -> Bool { entries[term] != nil }
    static func part(_ term: String) -> EnglishPart { entries[term]?.part ?? .unknown }
    static var phraseStarters: Set<String> {
        phrases
    }
    private static let phrases = Set(
        entries.keys.compactMap { key in
            key.contains(" ") ? key.split(separator: " ").first.map(String.init) : nil
        })

    public static func enrich(_ original: EnglishWord) -> EnglishWord {
        var word = original
        let term = word.key
        if let entry = entries[term] {
            if word.part == .unknown { word.part = entry.part }
            if word.part == entry.part || word.part == .phrase {
                if word.meaning.isEmpty { word.meaning = entry.meaning }
                if word.phonetic.isEmpty { word.phonetic = entry.phonetic }
                if word.synonyms.isEmpty { word.synonyms = EnglishText.items(entry.synonyms) }
                if word.antonyms.isEmpty { word.antonyms = EnglishText.items(entry.antonyms) }
                if word.derivatives.isEmpty { word.derivatives = EnglishText.items(entry.family) }
                if word.collocations.isEmpty { word.collocations = EnglishText.items(entry.usage) }
            }
        }
        if word.stem.isEmpty && word.prefix.isEmpty && word.suffix.isEmpty {
            if let (prefix, stem, suffix) = morphology[term] {
                word.prefix = prefix
                word.stem = stem
                word.suffix = suffix
            } else {
                for prefix in ["dis", "mis", "over", "under", "un", "re", "in"] where term.hasPrefix(prefix) {
                    let stem = String(term.dropFirst(prefix.count))
                    if entries[stem] != nil {
                        word.prefix = prefix
                        word.stem = stem
                        break
                    }
                }
                if word.stem.isEmpty {
                    for suffix in ["ment", "ness", "less", "able", "ful", "ly", "er"]
                    where term.hasSuffix(suffix) {
                        let stem = String(term.dropLast(suffix.count))
                        if entries[stem] != nil {
                            word.stem = stem
                            word.suffix = suffix
                            break
                        }
                    }
                }
            }
        }
        return word
    }
}
