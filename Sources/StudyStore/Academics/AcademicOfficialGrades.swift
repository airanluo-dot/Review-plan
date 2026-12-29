import Foundation
import StudyCore

/// A published mark is not an assessment and never contributes another
/// weighted item. A letter grade alone cannot establish a numeric percentage.
public struct AcademicOfficialGrade: Codable, Equatable, Sendable {
    public var percent: Double?
    public var mark: String?

    public init(percent: Double? = nil, mark: String? = nil) {
        self.percent = percent
        self.mark = mark
    }

    public func band(in school: AcademicSchool) -> AcademicBand? {
        if let mark { return school.bands.first { $0.mark == mark } }
        return percent.flatMap { AcademicGrade.band(for: $0, in: school) }
    }

    func validate(in school: AcademicSchool) throws {
        guard percent.map({ (0...100).contains($0) }) ?? true, band(in: school) != nil else {
            throw ContentError("学校成绩单", "请填写 0 至 100 的总评分数或本校已有的等级。请先核对学校评分规则。")
        }
    }
}

public struct AcademicTranscriptImpact: Sendable {
    public let school: String
    public let term: String
    public let previousGPA: Double?
    public let resultingGPA: Double?

    init(existing: AcademicRecord, proposed: AcademicRecord, term: AcademicTerm, school: AcademicSchool) {
        self.school = school.title
        self.term = term.title
        previousGPA = AcademicTranscript(record: existing, school: school, termID: term.id).gpa
        resultingGPA = AcademicTranscript(record: proposed, school: school, termID: term.id).gpa
    }
}

/// Course-level CSV explicitly targets one selected term. Do not infer records
/// from a title. A collision without an ID must be resolved by the user.
struct AcademicOfficialTable {
    static let template = ["id", "school", "term", "title", "credits", "percent", "mark"]
    let school: AcademicSchool
    let term: AcademicTerm
    private let courses: [AcademicCourse]

    init(record: AcademicRecord, termID: UUID?) throws {
        guard let term = record.terms.first(where: { $0.id == termID }),
            let school = record.schools.first(where: { $0.id == term.schoolID })
        else { throw ContentError("学校成绩单", "请先选择接收成绩单的学校和学期。") }
        self.term = term
        self.school = school
        self.courses = record.courses.filter { $0.termID == term.id }
    }

    func export() throws -> Data {
        var writer = AcademicCSV.Writer(Self.template)
        for course in courses {
            try Task.checkCancellation()
            guard let grade = course.officialGrade else { continue }
            try writer.append([
                course.id.uuidString, school.title, term.title, course.title, String(course.credits),
                grade.percent.map { String($0) } ?? "", grade.mark ?? "",
            ])
        }
        return writer.bytes
    }

    func courses(from data: Data) throws -> ([AcademicCourse], Int) {
        let current = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        func titleKey(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        }
        var names = Set(courses.map { titleKey($0.title) })
        var implicitNames = Set<String>()
        var imported: [AcademicCourse] = []
        var generated = 0
        try AcademicCSV.parse(data, template: Self.template) { row in
            guard imported.count < 100_000 else { throw ContentError("成绩单", "一次最多导入 100000 项。") }
            guard (row.value("school") ?? school.title) == school.title,
                (row.value("term") ?? term.title) == term.title
            else { throw ContentError("CSV 第 \(row.number) 条记录", "学校或学期名称与当前选择不符。") }
            guard let title = row.value("title") else { throw row.problem("title") }
            guard let credits: Double = try row.numeric("credits") else { throw row.problem("credits") }
            let grade = AcademicOfficialGrade(percent: try row.numeric("percent"), mark: row.value("mark"))
            try grade.validate(in: school)
            let supplied = try row.uuid("id")
            let key = titleKey(title)
            if (supplied == nil && names.contains(key)) || implicitNames.contains(key) {
                throw ContentError("CSV 第 \(row.number) 条记录", "本学期有同名课程，不能按名称认领成绩。请核对编号或手动编辑课程。")
            }
            names.insert(key)
            if supplied == nil {
                implicitNames.insert(key)
                generated += 1
            }
            let id = supplied ?? UUID()
            if let prior = current[id] {
                guard prior.title.utf8.elementsEqual(title.utf8),
                    prior.credits == credits, prior.officialGrade == grade
                else { throw ContentError("CSV 第 \(row.number) 条记录", "已有课程的名称、学分或成绩不同。请手动编辑，原值未替换。") }
                imported.append(prior)
            } else {
                var course = AcademicCourse(id: id, termID: term.id, title: title)
                course.credits = credits
                course.officialGrade = grade
                imported.append(course)
            }
        }
        return (imported, generated)
    }
}
