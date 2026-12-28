import Foundation
import StudyAtlas
import StudyCore
import StudyStore

/// Keep the original file identity and compare-and-swap token for the lifetime of
/// the sheet. A concurrent rescan must not silently authorize an old edit.
struct AtlasTimeDraft: Identifiable {
    let id = UUID()
    let item: AtlasNode
    let original: FileTime?
    let generation: UUID
}

struct AtlasProjection: Sendable {
    let tree: AtlasTree
    let scope: String
    let canopy: Canopy
    let folded: Set<String>
    let timeline: Chronology
    let times: [String: FileTime]
    let undated: [String]
    let undatedIDs: Set<String>
    let generation: UUID

    init(snapshot: Snapshot, cached: AtlasProjection?, root: String, folded: Set<String>, revealID: String?) throws
    {
        let cached = cached?.generation == snapshot.generation ? cached : nil
        let tree = try cached?.tree ?? AtlasTree(catalog: snapshot.catalog, loose: snapshot.loose)
        let chain = revealID.map { tree.chain(to: $0) } ?? []
        let scope = chain.isEmpty || chain.contains(root) ? root : AtlasTree.root
        self.folded = folded.subtracting(chain).filter { tree.nodes[$0] != nil }
        let canopy = try Canopy(tree: tree, root: scope, folded: self.folded)
        self.tree = tree
        self.scope = canopy.root
        self.canopy = canopy
        self.generation = snapshot.generation
        if let cached, cached.scope == canopy.root {
            self.timeline = cached.timeline
            self.times = cached.times
            self.undated = cached.undated
            self.undatedIDs = cached.undatedIDs
            return
        }
        var events = [Chronology.Event]()
        var times = [String: FileTime]()
        var undated = [String]()
        for id in tree.subtree(canopy.root) {
            try Task.checkCancellation()
            guard let node = tree.nodes[id], node.isFile else { continue }
            if snapshot.undated.contains(node.path) { undated.append(id); continue }
            guard let time = snapshot.fileTimes[node.path] else {
                throw ContentError(node.path, "缺少文件时间，请重新扫描资料库。")
            }
            events.append(.init(id: id, date: time.date))
            times[id] = time
        }
        self.timeline = Chronology(events: events)
        self.times = times
        self.undated = undated
        self.undatedIDs = Set(undated)
    }
}
