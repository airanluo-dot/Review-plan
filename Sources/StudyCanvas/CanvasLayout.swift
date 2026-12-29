import Foundation

/// Ephemeral source from the current library snapshot. Never copied into CanvasLayout.
public struct CanvasItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let text: String
    public let attachment: URL?
    public let revision: String
    public let libraryRoot: URL?

    public init(
        id: UUID, title: String, text: String, attachment: URL? = nil, revision: String = "",
        libraryRoot: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.text = text
        self.attachment = attachment?.isFileURL == true ? attachment : nil
        self.revision = revision
        self.libraryRoot = libraryRoot
    }

    public var dragValue: String { Self.dragPrefix + id.uuidString }
    static let dragPrefix = "review-plan:block:"

    static func reference(from string: String) -> UUID? {
        guard string.hasPrefix(dragPrefix), string.utf8.count == dragPrefix.utf8.count + 36 else { return nil }
        return UUID(uuidString: String(string.dropFirst(dragPrefix.count)))
    }
}

public struct CanvasNode: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public internal(set) var frame: CGRect
    /// Nil means a reference by id. An empty string is a valid new private note.
    public internal(set) var privateText: String?

    static let cardSize = CGSize(width: 336, height: 216)
    static let minSize = CGSize(width: 240, height: 144)
    static let maxSize = CGSize(width: 2048, height: 2048)
    static let gap: CGFloat = 24

    static func clamped(_ size: CGSize) -> CGSize {
        CGSize(
            width: min(maxSize.width, max(minSize.width, size.width)),
            height: min(maxSize.height, max(minSize.height, size.height)))
    }

    var isValid: Bool {
        abs(frame.origin.x) <= CanvasViewport.coordinateLimit
            && abs(frame.origin.y) <= CanvasViewport.coordinateLimit
            && (Self.minSize.width...Self.maxSize.width).contains(frame.size.width)
            && (Self.minSize.height...Self.maxSize.height).contains(frame.size.height)
    }
}

public struct CanvasLayout: Equatable, Sendable {
    public internal(set) var viewport = CanvasViewport()
    public internal(set) var nodes = [CanvasNode]()
    public private(set) var hiddenIDs = Set<UUID>()
    /// Private focus is separate from the last valid course reading anchor.
    public internal(set) var selectedNoteID: UUID?

    public init() {}

    public var referencedIDs: Set<UUID> {
        Set(nodes.lazy.filter { $0.privateText == nil }.map(\.id))
    }

    public func frame(for id: UUID) -> CGRect? {
        nodes.first { $0.id == id }?.frame
    }

    /// Newly discovered blocks follow the existing layout without reflowing
    /// the user's work. Missing blocks retain their positions for recovery.
    public mutating func include(_ items: [CanvasItem]) {
        var known = Set(nodes.lazy.map(\.id)).union(hiddenIDs)
        let newIDs = items.compactMap { known.insert($0.id).inserted ? $0.id : nil }
        guard !newIDs.isEmpty else { return }
        let columns = min(4, Int(ceil(sqrt(Double(newIDs.count)))))
        let startY = (nodes.lazy.map(\.frame.maxY).max() ?? -CanvasNode.gap) + CanvasNode.gap
        for (i, id) in newIDs.enumerated() {
            let x = CGFloat(i % columns) * (CanvasNode.cardSize.width + CanvasNode.gap)
            let y = startY + CGFloat(i / columns) * (CanvasNode.cardSize.height + CanvasNode.gap)
            var next = CGRect(origin: CGPoint(x: x, y: y), size: CanvasNode.cardSize)
            if y > CanvasViewport.coordinateLimit {
                next.origin.y = CGFloat(i / columns) * (CanvasNode.cardSize.height + CanvasNode.gap)
            }
            let node = CanvasNode(id: id, frame: next, privateText: nil)
            if node.isValid { nodes.append(node) }
        }
    }

    public mutating func move(_ ids: Set<UUID>, by delta: CGSize) {
        let active = nodes.indices.filter { ids.contains(nodes[$0].id) }
        let proposals = active.map { index -> CanvasNode in
            var node = nodes[index]
            node.frame = node.frame.offsetBy(dx: delta.width, dy: delta.height)
            return node
        }
        guard proposals.allSatisfy(\.isValid) else { return }
        for (index, node) in zip(active, proposals) { nodes[index] = node }
    }

    @discardableResult
    public mutating func addNote(_ text: String = "", centeredAt point: CGPoint) -> UUID? {
        let frame = CGRect(center: point, size: CanvasNode.cardSize)
        let note = CanvasNode(id: UUID(), frame: frame, privateText: text)
        guard note.isValid else { return nil }
        nodes.append(note)
        return note.id
    }

    public mutating func editNote(_ id: UUID, text: String) {
        guard let i = nodes.firstIndex(where: { $0.id == id && $0.privateText != nil }) else { return }
        nodes[i].privateText = text
    }

    public mutating func remove(_ ids: Set<UUID>) {
        if let selectedNoteID, ids.contains(selectedNoteID) { self.selectedNoteID = nil }
        hiddenIDs.formUnion(referencedIDs.intersection(ids))
        nodes.removeAll { ids.contains($0.id) }
    }

    public mutating func place(_ item: CanvasItem, centeredAt point: CGPoint) {
        let current = nodes.first { $0.id == item.id }
        guard current?.privateText == nil else { return }
        let frame = CGRect(center: point, size: current?.frame.size ?? CanvasNode.cardSize)
        let node = CanvasNode(id: item.id, frame: frame, privateText: nil)
        guard node.isValid else { return }
        hiddenIDs.remove(item.id)
        nodes.removeAll { $0.id == item.id }
        nodes.append(node)
    }

    /// Called only after the user chooses the replacement in the relink sheet.
    /// This never transfers notes, mastery or other progress to the new block.
    mutating func relink(_ missing: UUID, to item: CanvasItem) {
        guard missing != item.id,
            let old = nodes.first(where: { $0.id == missing && $0.privateText == nil }),
            !nodes.contains(where: { $0.id == item.id && $0.privateText != nil })
        else { return }
        remove([missing, item.id])
        hiddenIDs.remove(item.id)
        nodes.append(CanvasNode(id: item.id, frame: old.frame, privateText: nil))
    }

    mutating func resize(_ id: UUID, to size: CGSize) {
        guard let index = nodes.firstIndex(where: { $0.id == id }),
            size.width.isFinite, size.height.isFinite
        else { return }
        nodes[index].frame.size = CanvasNode.clamped(size)
    }

    mutating func scaleObjects(_ ids: Set<UUID>, factor: CGFloat) {
        guard factor.isFinite, factor > 0 else { return }
        for i in nodes.indices where ids.contains(nodes[i].id) {
            let old = nodes[i].frame.size
            nodes[i].frame.size = CanvasNode.clamped(CGSize(width: old.width * factor, height: old.height * factor))
        }
    }
}

// A newer build may add fields to private data. Keep the entire original
// archive read-only in that case instead of silently dropping unknown fields.
private struct ArchiveKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension Decoder {
    func checkCanvasFields(_ names: Set<String>) throws {
        let keys = try container(keyedBy: ArchiveKey.self).allKeys
        guard keys.allSatisfy({ names.contains($0.stringValue) }) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: codingPath,
                    debugDescription: "画布包含当前版本不认识的字段。请升级后重试。"))
        }
    }
}

extension CanvasNode {
    public init(from decoder: Decoder) throws {
        try decoder.checkCanvasFields(["id", "frame", "privateText"])
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        frame = try box.decode(CGRect.self, forKey: .frame)
        privateText = box.contains(.privateText) ? try box.decode(String.self, forKey: .privateText) : nil
        guard isValid else {
            throw DecodingError.dataCorruptedError(forKey: .frame, in: box, debugDescription: "画布对象的位置或大小无效。")
        }
    }
}

extension CanvasLayout: Codable {
    private enum CodingKeys: CodingKey { case version, viewport, nodes, hiddenIDs, selectedNoteID }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(1, forKey: .version)
        try box.encode(viewport, forKey: .viewport)
        try box.encode(nodes, forKey: .nodes)
        try box.encodeIfPresent(selectedNoteID, forKey: .selectedNoteID)
        try box.encode(hiddenIDs.sorted { $0.uuidString < $1.uuidString }, forKey: .hiddenIDs)
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        guard try box.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: box, debugDescription: "需要更新版本才能还原画布。")
        }
        try decoder.checkCanvasFields(["version", "viewport", "nodes", "hiddenIDs", "selectedNoteID"])
        viewport = try box.decode(CanvasViewport.self, forKey: .viewport)
        nodes = try box.decode([CanvasNode].self, forKey: .nodes)
        selectedNoteID = try box.decodeIfPresent(UUID.self, forKey: .selectedNoteID)
        if let selectedNoteID, !nodes.contains(where: { $0.id == selectedNoteID && $0.privateText != nil }) {
            throw DecodingError.dataCorruptedError(
                forKey: .selectedNoteID, in: box, debugDescription: "选中的个人推演不存在。")
        }
        let hidden = try box.decode([UUID].self, forKey: .hiddenIDs)
        hiddenIDs = Set(hidden)
        let seen = Set(nodes.lazy.map(\.id))
        guard seen.count == nodes.count, seen.isDisjoint(with: hiddenIDs),
            hidden.count == hiddenIDs.count
        else {
            throw DecodingError.dataCorruptedError(forKey: .nodes, in: box, debugDescription: "画布有重复 ID 或无效位置。")
        }
    }
}

extension CGRect {
    init(center: CGPoint, size: CGSize) {
        self.init(
            x: center.x - size.width / 2, y: center.y - size.height / 2,
            width: size.width, height: size.height)
    }
    var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
}

extension CanvasLayout {
    /// A single-object nudge on a large board must not keep the entire previous
    /// layout alive for every undo step. Save order only when it actually changed.
    struct Undo: Sendable {
        private let restore: [UUID: CanvasNode]
        private let remove: Set<UUID>
        private let order: [UUID]?
        private let toggleHidden: Set<UUID>
        private let selectedNoteID: UUID?

        init(target: CanvasLayout, current: CanvasLayout) {
            let currentByID = Dictionary(uniqueKeysWithValues: current.nodes.map { ($0.id, $0) })
            restore = Dictionary(
                uniqueKeysWithValues: target.nodes.compactMap { node in
                    node != currentByID[node.id] ? (node.id, node) : nil
                })
            let targetIDs = target.nodes.map(\.id)
            remove = Set(currentByID.keys).subtracting(targetIDs)
            order = targetIDs == current.nodes.map(\.id) ? nil : targetIDs
            toggleHidden = target.hiddenIDs.symmetricDifference(current.hiddenIDs)
            selectedNoteID = target.selectedNoteID
        }

        func applied(to current: CanvasLayout) -> CanvasLayout {
            var result = current
            result.hiddenIDs.formSymmetricDifference(toggleHidden)
            result.selectedNoteID = selectedNoteID
            if let order {
                let currentByID = Dictionary(uniqueKeysWithValues: current.nodes.map { ($0.id, $0) })
                let known = Set(order).union(remove)
                result.nodes = order.compactMap { restore[$0] ?? currentByID[$0] }
                // Preserve blocks added by an external update after this edit.
                result.nodes += current.nodes.filter { !known.contains($0.id) }
            } else {
                result.nodes = current.nodes.map { restore[$0.id] ?? $0 }
            }
            return result
        }
    }
}

extension CanvasLayout {
    /// Insert an explicitly requested private calculation beside the current
    /// reference. Do not reflow existing nodes or resurrect a hidden reference.
    @discardableResult
    public mutating func addCalculation(
        _ markdown: String, beside source: UUID?, viewportSize: CGSize = CGSize(width: 520, height: 360)
    ) -> UUID? {
        guard !markdown.isEmpty, viewportSize.width.isFinite, viewportSize.height.isFinite,
            viewportSize.width > 0 && viewportSize.height > 0
        else { return nil }
        var state = CanvasInteraction(layout: self, selection: source)
        state.size = viewportSize
        let target = state.notePlacement()
        guard let id = addNote(markdown, centeredAt: target.center) else { return nil }
        selectedNoteID = id
        viewport = target.viewport
        if let note = frame(for: id), !CGRect(origin: .zero, size: viewportSize).contains(viewport.screen(note)) {
            viewport.fit(note, in: viewportSize)
        }
        return id
    }
}
