import Foundation
import StudyCore

extension VaultFormat {
    func mergedNode(_ id: UUID, inputs: VaultInputs, preferred: VaultChoice?) throws -> VaultNode? {
        let b = inputs.base?.node(id), l = inputs.local.node(id), r = inputs.remote.node(id)
        if l == r || l == b { return r }
        if r == b { return l }
        guard let l, let r else {
            throw VaultOverlap("一方移动或编辑了另一方删除的内容。", entity: id)
        }
        do {
            let slot = try vaultChoose(b?.slot, l.slot, r.slot, reason: "两端把同一项移到了不同位置。", preferred: preferred)
            guard let slot else { throw CloudTransportError.invalidObject }
            let blob: VaultBlob
            switch l.kind {
            case "module":
                blob = try mergingDocument(b?.blob, l.blob, r.blob, path: slot.name, preferred: preferred)
            case "attachment":
                return try mergeAsset(base: b, local: l, remote: r, slot: slot, preferred: preferred)
            default:
                blob = try mergingRecord(b?.blob, l.blob, r.blob, preferred: preferred)
            }
            return VaultNode(id: id, kind: l.kind, slot: slot, blob: blob, asset: nil)
        } catch var collision as VaultOverlap {
            if let preferred, preferred != .both { return preferred == .local ? l : r }
            collision.entity = id
            throw collision
        }
    }

    func mergeRegistry(
        lesson: UUID, actual: [VaultAttachment], inputs: VaultInputs, preferred: VaultChoice?,
        into files: inout [String: VaultBlob]
    ) throws {
        let base = inputs.base?.index.registries[lesson]
        let local = inputs.local.index.registries[lesson]
        let remote = inputs.remote.index.registries[lesson]
        if actual.isEmpty, local == nil && remote == nil { return }
        if actual.isEmpty, (local == nil && remote == base) || (remote == nil && local == base) { return }
        var additional: VaultFields
        do {
            additional = try combiningFields(
                base?.additional ?? [:], local?.additional ?? [:], remote?.additional ?? [:], preferred: preferred)
        } catch var problem as VaultOverlap {
            guard let preferred, preferred != .both else {
                problem.path = inputs.manifest.registryPath(lesson)
                throw problem
            }
            additional = (preferred == .local ? local : remote)?.additional ?? [:]
        }
        let items = actual.sorted { $0.id.vaultString < $1.id.vaultString }
        let path =
            inputs.remote.index.registryPaths[lesson] ?? inputs.local.index.registryPaths[lesson]
            ?? inputs.manifest.registryPath(lesson)
        for side in [inputs.remote, inputs.local] {
            if let registry = side.index.registries[lesson], registry.additional == additional,
                registry.attachments.sorted(by: { $0.id.vaultString < $1.id.vaultString }) == items,
                let name = side.index.registryPaths[lesson]
            {
                files[path] = side.snapshot.files[name]
                return
            }
        }
        var registry = VaultRegistry(lessonId: lesson, attachments: items)
        registry.additional = additional
        files[path] = try objects.store(registry.encoded())
    }

    func mergePrivateValue(
        _ path: String, inputs: VaultInputs, preferred: VaultChoice?
    ) throws -> VaultBlob? {
        let b = inputs.base?.snapshot.files[path], l = inputs.local.snapshot.files[path],
            r = inputs.remote.snapshot.files[path]
        if l == r || l == b { return r }
        if r == b { return l }
        guard let l, let r else {
            throw VaultOverlap("一方删除了另一方编辑的私人记录。", path: path)
        }
        let category = String(path.dropFirst(inputs.manifest.stateRoot.count + 1).prefix(while: { $0 != "/" }))
        let local = try personalRecord(l, category: category)
        let remote = try personalRecord(r, category: category)
        let base = try b.map { try personalRecord($0, category: category) }
        guard local.id == remote.id, local.role == remote.role else { throw VaultWire.error("role") }
        if local == remote || local == base { return r }
        if remote == base { return l }
        let result: PortableValue
        do {
            switch (local.value, remote.value) {
            case (.entry(let a), .entry(let z)):
                var initial = ProgressEntry()
                if case .entry(let prior) = base?.value { initial = prior }
                var next = ProgressEntry()
                let note = try vaultChoose(
                    Data(initial.note.utf8), Data(a.note.utf8), Data(z.note.utf8),
                    reason: "双方更改了同一条私人备注。", preferred: preferred)
                next.note = String(decoding: note, as: UTF8.self)
                next.mastery = try vaultChoose(
                    initial.mastery, a.mastery, z.mastery, reason: "掌握程度有两种修改。", preferred: preferred)
                next.favorite = try vaultChoose(
                    initial.favorite, a.favorite, z.favorite, reason: "收藏状态有两种修改。", preferred: preferred)
                result = .entry(next)
            case (.positions(let a), .positions(let z)):
                var initial = [UUID: ReadingPosition]()
                if case .positions(let old) = base?.value { initial = old }
                var combined = [UUID: ReadingPosition]()
                for key in Set(a.keys).union(z.keys).union(initial.keys) {
                    combined[key] = try vaultChoose(
                        initial[key], a[key], z[key], reason: "同一设备的续读位置有两份修改。", preferred: preferred)
                }
                if combined.isEmpty { return nil }
                result = .positions(combined)
            case (.board(let a, let x), .board(let z, let y)):
                var old: VaultBoard?
                var versions = [VaultBoardVersion]()
                if case .board(let prior, let copies) = base?.value {
                    old = prior
                    versions = copies
                }
                let left = Dictionary(uniqueKeysWithValues: x.map { ($0.id, $0) })
                let right = Dictionary(uniqueKeysWithValues: y.map { ($0.id, $0) })
                let initial = Dictionary(uniqueKeysWithValues: versions.map { ($0.id, $0) })
                var alternatives = [VaultBoardVersion]()
                for key in Set(left.keys).union(right.keys).union(initial.keys) {
                    if let copy = try vaultChoose(
                        initial[key], left[key], right[key], reason: "同一白板副本有两份修改。", preferred: preferred)
                    {
                        alternatives.append(copy)
                    }
                }
                let board: VaultBoard
                if a == z || a == old {
                    board = z
                } else if z == old {
                    board = a
                } else {
                    guard let preferred else { throw VaultOverlap("白板在两端都发生过编辑。请选择版本或保留两份。") }
                    board = preferred == .local ? a : z
                    let alternate = preferred == .local ? z : a
                    if !alternatives.contains(where: { $0.board == alternate }) {
                        alternatives.append(.init(id: UUID(), saved: Date(), board: alternate))
                    }
                }
                result = .board(board, alternatives.sorted { $0.id.vaultString < $1.id.vaultString })
            case (.review, .review):
                throw ContentError(path, "同一复习事件编号对应不同的原始记录。请核对来源。")
            default:
                throw VaultOverlap("同一私人记录的两份修改无法自动合并。")
            }
        } catch var overlap as VaultOverlap {
            if let preferred, preferred != .both { return preferred == .local ? l : r }
            overlap.path = path
            throw overlap
        }
        return try objects.store(PortableRecord(id: local.id, role: local.role, value: result).encoded())
    }

    func renderGroup(
        _ group: VaultGroup, inputs: VaultInputs, preferred: VaultChoice? = nil
    ) throws -> [String: VaultBlob] {
        var output = [String: VaultBlob]()
        var paths = [UUID: String]()
        var occupied = [String: UUID]()
        var assets = [UUID: [VaultAttachment]]()
        let nodes = try group.ids.sorted { $0.vaultString < $1.vaultString }
            .compactMap { try mergedNode($0, inputs: inputs, preferred: preferred) }
            .sorted { $0.level < $1.level }
        let sides = inputs.sides
        for node in nodes {
            let parent: String
            if let id = node.slot.parent {
                if let directory = paths[id] {
                    parent = directory
                } else if !group.ids.contains(id), let foreign = inputs.remote.index.entities[id]?.directory {
                    parent = foreign
                } else {
                    throw VaultOverlap("父目录被删除，但另一端添加或移入了新内容。", entity: node.id)
                }
            } else {
                parent = inputs.manifest.contentRoot
            }
            let destination = parent + "/" + node.slot.name
            let file = node.level < 3 ? destination + "/review.json" : destination
            let key = ContentPath.key(file)
            guard occupied[key] == nil else {
                throw VaultOverlap("两份不同身份的资料使用了相同位置。", path: file, entity: node.id)
            }
            occupied[key] = node.id
            paths[node.id] = destination
            output[file] = node.blob
            if let asset = node.asset, let lesson = node.slot.parent { assets[lesson, default: []].append(asset) }
        }

        for lesson in group.lessons where paths[lesson] != nil {
            try mergeRegistry(
                lesson: lesson, actual: assets[lesson] ?? [], inputs: inputs,
                preferred: preferred, into: &output)
        }
        for path in group.state.sorted() {
            output[path] = try mergePrivateValue(path, inputs: inputs, preferred: preferred)
        }
        for id in group.fileTimes.sorted(by: { $0.vaultString < $1.vaultString }) {
            guard let actual = paths[id] else { continue }
            let path =
                inputs.remote.index.fileTimePaths[id] ?? inputs.local.index.fileTimePaths[id]
                ?? inputs.manifest.syncRoot + "/file-times/" + id.vaultString + ".json"
            output[path] = try mergedFileMoment(
                id, path: path, inputs: inputs,
                resultingBlob: output[actual], preferred: preferred)
        }
        var deleted = [UUID: VaultSubject](), restored = Set<UUID>(), explicitRestores = Set<VaultSubject>()
        for operation in group.operations {
            for side in sides {
                guard let path = side.index.operationPaths[operation],
                    let blob = side.index.operationBlobs[operation]
                else { continue }
                guard output[path] == nil || output[path] == blob else {
                    throw ContentError(path, "不可变操作记录发生冲突。")
                }
                output[path] = blob
                if let deletion = side.index.tombstones[operation] { deleted[operation] = deletion.subject }
                if let restore = side.index.restores[operation] {
                    restored.insert(restore.restoresDeletionId)
                    if inputs.base?.index.restores[operation] == nil
                        && side.index.subjectPaths[restore.subject] != nil
                    {
                        explicitRestores.insert(restore.subject)
                    }
                }
            }
        }
        var blocks = Set<UUID>()
        for node in nodes where node.kind == "module" {
            guard let path = paths[node.id] else { throw CloudTransportError.invalidObject }
            let module = try documentFacts(node.blob, path: path)
            guard module.blockIDs.allSatisfy({ blocks.insert($0).inserted }),
                module.references.allSatisfy({ output[$0] != nil })
            else {
                throw VaultOverlap("合并后出现重复内容块或缺少被引用的原件。", entity: node.id)
            }
        }
        let open = Set(deleted.compactMap { restored.contains($0.key) ? nil : $0.value })
        for subject in Set(deleted.values).sorted(by: { $0.key < $1.key }) {
            let live: Bool
            if subject.kind == "block" {
                live = blocks.contains(subject.id)
            } else if subject.scope == nil && subject.kind != "review-event" {
                live = paths[subject.id] != nil
            } else {
                live = sides.contains { side in side.index.subjectPaths[subject].map { output[$0] != nil } ?? false
                }
            }
            if open.contains(subject) {
                if live || explicitRestores.contains(subject) {
                    throw VaultOverlap("另一次未解除的删除与现有内容冲突。", entity: subject.id)
                }
            } else if !live {
                // Two individually valid partial restore sets may cover all
                // deletes when combined, without either side having the bytes.
                // Keep this group unresolved while independent work can sync.
                let witness = sides.lazy.compactMap { side in
                    side.index.tombstones.values.first(where: { $0.subject == subject })?.additional[
                        "observedPath"]?.text
                }.first
                throw VaultOverlap(
                    "两边的恢复记录合起来缺少原文。请先保留云端的删除状态，再从版本历史恢复。",
                    path: witness, entity: subject.id, needsHistory: true)
            }
        }
        return output
    }
}
