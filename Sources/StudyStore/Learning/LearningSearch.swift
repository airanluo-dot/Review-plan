import Foundation
import StudyCore

/// A navigation hint is never a storage key. A hit is resolved again against
/// the active library and may be stale if another window deleted its owner.
public enum LearningArea: String, CaseIterable, Codable, Identifiable, Sendable {
    case math, english, academics, classroom

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .math: "数学"
        case .english: "英语"
        case .academics: "课程与学业"
        case .classroom: "课堂资料"
        }
    }
}

public struct LearningSearchItem: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let area: LearningArea
    public let title: String
    public let detail: String
    public let isCard: Bool

    public init(id: UUID, area: LearningArea, title: String, detail: String, isCard: Bool = false) {
        self.id = id
        self.area = area
        self.title = title
        self.detail = detail
        self.isCard = isCard
    }

    public func matches(_ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return title.range(of: query, options: options) != nil
            || detail.range(of: query, options: options) != nil
    }
}
