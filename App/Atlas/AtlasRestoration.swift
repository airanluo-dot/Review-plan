import Foundation
import StudyAtlas

enum AtlasMode: String, CaseIterable, Codable {
    case tree, timeline

    var title: String { self == .tree ? "世界树" : "超级时间线" }

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        let raw = try field.decode(String.self)
        switch raw {
        case "世界树", "tree": self = .tree
        case "超级时间线", "timeline": self = .timeline
        default: throw DecodingError.dataCorruptedError(in: field, debugDescription: "无法恢复这个视图")
        }
    }

    var symbol: String { self == .tree ? "tree" : "point.3.connected.trianglepath.dotted" }
}

/// Only disposable interface preferences are kept here. Event times are private
/// library data and never depend on the life of a window.
struct AtlasPreferences: Codable {
    var version = 1
    var libraryKey: String?
    var mode: AtlasMode?
    var scope = AtlasTree.root
    var selected: String?
    var folded = Set<String>()
    var treeCamera = AtlasCamera()
    var timeline = TimeViewport()
    var fitTree = true
    var fitTime = true
    var size: CGSize = .zero

    var isValid: Bool {
        version == 1 && treeCamera.isValid && timeline.isValid
            && size.width.isFinite && size.height.isFinite
            && (0...100000).contains(size.width) && (0...100000).contains(size.height)
    }
}

/// macOS can restore each scene independently. Only the most recently
/// manipulated window may update the per-library fallback for a fresh launch.
@MainActor struct AtlasRestoration {
    private static var lastInteraction = [String: UUID]()
    private let key: String

    init(_ location: LibraryLocation) {
        key = "ReviewPlan.Atlas." + LibraryLocation.profile + "." + location.id
    }

    func interacted(in window: UUID) { Self.lastInteraction[key] = window }

    func read(from owner: Session) -> AtlasPreferences? {
        func decoded(_ data: Data?) -> AtlasPreferences? {
            guard let data, let state = try? JSONDecoder().decode(AtlasPreferences.self, from: data), state.isValid
            else { return nil }
            return state
        }
        if let scene = decoded(owner.atlasRestoration?.wrappedValue), scene.libraryKey == key { return scene }
        guard let fallback = decoded(UserDefaults.standard.data(forKey: key)),
            fallback.libraryKey == nil || fallback.libraryKey == key
        else { return nil }
        return fallback
    }

    func save(_ preferences: AtlasPreferences, in owner: Session) {
        guard preferences.isValid else { return }
        var archive = preferences
        archive.libraryKey = key
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(archive) else { return }
        if owner.atlasRestoration?.wrappedValue != bytes { owner.atlasRestoration?.wrappedValue = bytes }
        if Self.lastInteraction[key] == owner.windowID, UserDefaults.standard.data(forKey: key) != bytes {
            UserDefaults.standard.set(bytes, forKey: key)
        }
    }
}
