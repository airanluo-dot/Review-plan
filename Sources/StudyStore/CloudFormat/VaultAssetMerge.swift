import Foundation
import StudyCore

extension VaultFormat {
    /// The Git blob, payload size, content hash, storage kind and object ID are
    /// one version. Never assemble an old pointer with a new digest or length.
    /// Location and descriptive fields are independent of this payload choice.
    func mergeAsset(
        base: VaultNode?, local: VaultNode, remote: VaultNode, slot: VaultNode.Slot, preferred: VaultChoice?
    ) throws -> VaultNode {
        guard let left = local.asset, let right = remote.asset else { throw CloudTransportError.invalidObject }
        let reason = "两端更换了原件或改变了存储方式，请选择要保留的版本。"
        let version = try vaultChoose(base?.blob, local.blob, remote.blob, reason: reason, preferred: preferred)
        guard let version else { throw CloudTransportError.invalidObject }
        let selected: VaultAttachment
        if local.blob == remote.blob {
            // A contradictory registry for the same blob must never select a
            // digest by accident. An explicit choice only selects one record.
            let hash = try vaultChoose(
                base?.asset?.contentHash.hex, left.contentHash.hex, right.contentHash.hex,
                reason: reason, preferred: preferred)
            selected = hash == right.contentHash.hex ? right : left
        } else {
            selected = version == local.blob ? left : right
        }
        var output = selected
        output.relativePath = slot.name
        output.mediaType =
            try vaultChoose(
                base?.asset?.mediaType, left.mediaType, right.mediaType,
                reason: "附件类型有两种改动。", preferred: preferred) ?? selected.mediaType
        output.additional = try combiningFields(
            base?.asset?.additional ?? [:], left.additional, right.additional, preferred: preferred)
        output.contentHash.additional = try combiningFields(
            base?.asset?.contentHash.additional ?? [:], left.contentHash.additional, right.contentHash.additional,
            preferred: preferred)
        output.storage.additional = try combiningFields(
            base?.asset?.storage.additional ?? [:], left.storage.additional, right.storage.additional,
            preferred: preferred)
        if output.storage.kind == "git", left.storage.gitBlobOid != nil || right.storage.gitBlobOid != nil {
            output.storage.gitBlobOid = version.oid
        }
        return VaultNode(id: local.id, kind: local.kind, slot: slot, blob: version, asset: output)
    }

    /// A cross-lesson location dispute can also move the referring document.
    /// If automatic link composition is unsafe, take the chosen side's complete
    /// layout. Still carry across a separate one-sided edit to the original.
    func preserveIndependentAssetEdits(
        in files: inout [String: VaultBlob], group: VaultGroup, inputs: VaultInputs, choice: VaultChoice
    ) throws {
        let chosen = choice == .local ? inputs.local : inputs.remote
        var registries = [UUID: VaultRegistry]()
        for id in group.ids {
            guard let node = chosen.node(id), node.kind == "attachment", let lesson = node.slot.parent,
                let path = chosen.index.entities[id]?.path,
                let local = inputs.local.node(id), let remote = inputs.remote.node(id),
                let base = inputs.base?.node(id), node.blob == base.blob, local.blob != remote.blob
            else { continue }
            let merged = try mergeAsset(
                base: base, local: local, remote: remote, slot: node.slot, preferred: choice)
            guard let asset = merged.asset, var registry = registries[lesson] ?? chosen.index.registries[lesson],
                let offset = registry.attachments.firstIndex(where: { $0.id == id })
            else { throw CloudTransportError.invalidObject }
            files[path] = merged.blob
            registry.attachments[offset] = asset
            registries[lesson] = registry
        }
        for (lesson, registry) in registries {
            let path = chosen.index.registryPaths[lesson] ?? inputs.manifest.registryPath(lesson)
            files[path] = try objects.store(registry.encoded())
        }
    }
}
