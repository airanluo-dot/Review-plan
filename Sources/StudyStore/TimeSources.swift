import Foundation
import StudyCore

/// A resolved instant and its provenance. Display equality ignores the hidden
/// file stamp, but committing a change must compare that stamp as well.
public struct FileTime: Sendable, Equatable {
    public enum Source: String, Sendable { case personal, document, lesson, file }

    public let date: Date
    public let source: Source
    public var canOverride: Bool { token?.identity != nil }
    var fileMoment: FileMoment? { token?.stamp.moment }

    fileprivate struct Token: Equatable, Sendable {
        let root: URL
        let home: URL
        let identity: String?
        let role: UUID?
        let stamp: Stamp
        let lessonTime: String?
    }
    fileprivate let token: Token?

    /// For synthetic previews. Only values issued by the library can authorize an edit.
    public init(date: Date, source: Source) {
        self.date = date
        self.source = source
        token = nil
    }

    fileprivate init(date: Date, source: Source, token: Token) {
        self.date = date
        self.source = source
        self.token = token
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.date == rhs.date && lhs.source == rhs.source
    }
}

/// Strict civil components, independent of the current calendar, locale, DST and time zone.
/// Keep the fractional part separate from Foundation formatters, which may truncate to milliseconds.
enum EventClock {
    static func valid(_ value: Date) -> Bool {
        value.timeIntervalSince1970.isFinite
            && (-62_135_596_800..<253_402_300_800).contains(value.timeIntervalSince1970)
    }

    static func parse(_ text: String) -> Date? {
        guard (10...35).contains(text.utf8.count) else { return nil }
        let bytes = Array(text.utf8)
        func integer(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var number = 0
            for byte in bytes[start..<(start + count)] {
                guard (48...57).contains(byte) else { return nil }
                number = number * 10 + Int(byte - 48)
            }
            return number
        }
        guard bytes[4] == 45, bytes[7] == 45, let year = integer(0, 4), year > 0,
            let month = integer(5, 2), (1...12).contains(month), let day = integer(8, 2)
        else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let ceilings = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...ceilings[month - 1]).contains(day) else { return nil }

        // Count complete Gregorian years and days since 0001-01-01 without a historical calendar cutover.
        let prior = year - 1
        let days =
            prior * 365 + prior / 4 - prior / 100 + prior / 400 + ceilings.prefix(month - 1).reduce(0, +) + day - 1
        var seconds = (days - 730_485) * 86_400  // 0001-01-01 to Foundation's 2001-01-01
        var fraction = 0.0
        if bytes.count != 10 {
            guard bytes.count >= 20, [84, 116].contains(bytes[10]), bytes[13] == 58, bytes[16] == 58,
                let hour = integer(11, 2), hour < 24, let minute = integer(14, 2), minute < 60,
                let second = integer(17, 2), second < 60
            else { return nil }
            seconds += hour * 3600 + minute * 60 + second
            var i = 19
            if bytes[i] == 46 {
                i += 1
                let start = i
                while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
                guard (1...9).contains(i - start), let numerator = integer(start, i - start) else { return nil }
                fraction = Double(numerator) / pow(10.0, Double(i - start))
            }
            if i + 6 == bytes.count, bytes[i] == 43 || bytes[i] == 45 {
                guard bytes[i + 3] == 58, let hours = integer(i + 1, 2), hours < 24,
                    let minutes = integer(i + 4, 2), minutes < 60
                else { return nil }
                seconds -= (bytes[i] == 43 ? 1 : -1) * (hours * 3600 + minutes * 60)
            } else if !(i + 1 == bytes.count && [90, 122].contains(bytes[i])) {
                return nil
            }
        }
        let date = Date(timeIntervalSinceReferenceDate: Double(seconds) + fraction)
        return valid(date) ? date : nil
    }
}

extension Library {
    func resolveTimes(
        catalog: Catalog, tree: Tree, loose: [String], personal: Personal, warnings: inout [String]
    ) throws -> [String: FileTime] {
        var result = [String: FileTime]()
        let paths = Dictionary(uniqueKeysWithValues: catalog.filesByIdentity.map { ($0.value, $0.key) })

        func declared(_ header: Header, at path: String) -> Date? {
            guard let raw = header.eventTime else { return nil }
            guard let date = EventClock.parse(raw) else {
                warnings.append("\(path) — eventTime 无法识别。已保留原文，时间线使用下一级时间来源。")
                return nil
            }
            return date
        }

        func insert(_ path: String, lesson: Lesson?, inherited: Date?, module: StudyModule? = nil) throws {
            guard let stamp = tree.stamps[path] else { throw ContentError(path, "无法确认文件时间，请重新扫描") }
            let identity = paths[path]
            let token = FileTime.Token(
                root: root, home: home, identity: identity,
                role: module?.id ?? lesson?.id, stamp: stamp, lessonTime: lesson?.folder.header.eventTime)
            let declaredDate = module.flatMap { declared($0.header, at: path) }
            if let identity, let user = personal.eventTimes?[identity] {
                result[path] = FileTime(date: user, source: .personal, token: token)
            } else if let declaredDate {
                result[path] = FileTime(date: declaredDate, source: .document, token: token)
            } else if let inherited {
                result[path] = FileTime(date: inherited, source: .lesson, token: token)
            } else {
                result[path] = FileTime(date: stamp.moment.date, source: .file, token: token)
            }
        }
        for lesson in catalog.lessons {
            try Task.checkCancellation()
            let inherited = declared(lesson.folder.header, at: lesson.path + "/review.json")
            for module in lesson.modules {
                try insert(module.path, lesson: lesson, inherited: inherited, module: module)
            }
            for path in lesson.attachments { try insert(path, lesson: lesson, inherited: inherited) }
        }
        for path in loose { try insert(path, lesson: nil, inherited: nil) }
        return result
    }

    /// A personal date never changes a document, its raw header, attachment bytes or its modification time.
    /// The same CAS check protects both assigning a time and reverting to automatic time.
    public func setEventTime(path: String, expected: FileTime, to date: Date?) throws -> Snapshot {
        if let date, !EventClock.valid(date) { throw ContentError(path, "日期超出支持范围") }
        return try mutate(date == nil ? "恢复资料时间" : "指定个人时间", privateOnly: true) { current, copy in
            guard let live = current.fileTimes[path], live == expected,
                let token = live.token, token == expected.token
            else {
                throw ContentError(path, "所选资料或日期已变化。已保留当前设置，请刷新后重试。")
            }
            guard let identity = token.identity, let role = token.role else {
                throw ContentError(path, "请先将散件导入资料库，再指定个人时间")
            }
            guard copy.personal.eventTimes?[identity] != date else { return }
            try copy.personal.observe(role, as: current.catalog.roles[role])
            if copy.personal.eventTimes == nil { copy.personal.eventTimes = [:] }
            copy.personal.eventTimes?[identity] = date
            if copy.personal.eventTimes?.isEmpty == true { copy.personal.eventTimes = nil }
        }
    }
}
