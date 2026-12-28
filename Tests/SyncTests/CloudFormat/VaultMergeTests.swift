import Foundation
import StudyCore
import Testing

@testable import StudyStore

struct VaultMergeTests {
    @Test func combinesIndependentLessonsAndKeepsUnmanagedGitFiles() throws {
        let f = VaultTestKit(), base = try f.make(other: true)
        var local = base, remote = base
        local.files[f.path] = try f.document("本机")
        remote.files[f.otherPath] = try f.otherDocument("云端")
        remote.files["README.md"] = try f.store.store(Data("仓库说明".utf8))
        local.files["private/password.txt"] = try f.store.store(Data("不应上传".utf8))
        let merged = try f.merged(base, local, remote)
        #expect(merged.conflicts.isEmpty)
        #expect(merged.candidate.files[f.path] == local.files[f.path])
        #expect(merged.candidate.files[f.otherPath] == remote.files[f.otherPath])
        #expect(merged.candidate.files["README.md"] == remote.files["README.md"])
        #expect(merged.candidate.files["private/password.txt"] == nil)
        #expect(merged.candidate == merged.working)
        let restart = try f.merged(merged.candidate, merged.working, merged.candidate)
        #expect(restart.candidate == merged.candidate && restart.conflicts.isEmpty)
    }

    @Test func noBaseDoesNotDeleteOrGuessByName() throws {
        let f = VaultTestKit(), sample = try f.make()
        let empty = try f.empty()
        #expect(try f.merged(nil, empty, sample).candidate == sample)
        #expect(try f.merged(nil, sample, empty).candidate == sample)
        var other = sample
        other.files[f.path] = try f.otherDocument("同名新文档")
        let result = try f.merged(nil, sample, other)
        #expect(result.conflicts.count == 1)
        #expect(result.candidate == other)
        #expect(result.working == sample)
        let decision = try #require(result.conflicts.first)
        let choice = try f.merged(nil, sample, other, choices: [decision.id: .both])
        let index = try f.format.validate(choice.candidate)
        #expect(index.entities.values.filter { $0.kind == "lesson" }.count == 2)
        #expect(index.entities.values.filter { $0.kind == "module" }.count == 2)
    }

    @Test func retainsMarkersUnknownFieldsCRLFAndIndependentBlockEdits() throws {
        let f = VaultTestKit()
        var base = try f.make()
        let original = """
            <!-- module {"version":1,"id":"\(f.module)","title":"标题","custom":{"key":25}} -->
            <!-- block {"id":"\(f.first)","custom":"保留"} -->
            甲
            ~~~
            <!-- block {"id":"\(UUID())"} -->
            ~~~
            <!-- block {"id":"\(f.second)"} -->
            乙
            """.replacingOccurrences(of: "\n", with: "\r\n")
        base.files[f.path] = try f.store.store(Data(original.utf8))
        var local = base, remote = base
        local.files[f.path] = try f.store.store(
            Data(
                original.replacingOccurrences(of: "甲", with: "新的甲")
                    .replacingOccurrences(of: "标题", with: "新标题").utf8))
        remote.files[f.path] = try f.store.store(
            Data(
                original.replacingOccurrences(of: "乙", with: "新的乙")
                    .replacingOccurrences(of: #""key":25"#, with: #""key":26"#).utf8))
        let result = try f.merged(base, local, remote)
        #expect(result.conflicts.isEmpty)
        let text = try f.text(f.path, result.candidate)
        #expect(text.contains("新的甲\r\n") && text.hasSuffix("新的乙"))
        #expect(text.contains(#""custom":"保留""#))
        #expect(text.contains(#""custom":{"key":26}"#))
        let parsed = try Markdown.parse(text, at: f.path)
        #expect(parsed.header.title == "新标题")
        #expect(parsed.blocks.map(\.id) == [f.first, f.second])
        #expect(parsed.blocks.first?.text.contains("<!-- block ") == true)
    }

    @Test func insertsReordersAndPreservesIndependentBodyChanges() throws {
        let f = VaultTestKit(), base = try f.make()
        let extra = UUID()
        var local = base, remote = base
        let header = Header(id: f.module, title: f.title, kind: "text")
        let order = [(f.second, "乙"), (extra, "新段落"), (f.first, "甲")]
        local.files[f.path] = try f.store.store(Data(Markdown.make(header: header, blocks: order).utf8))
        remote.files[f.path] = try f.document("另一段改动")
        let merged = try f.merged(base, local, remote)
        #expect(merged.conflicts.isEmpty)
        let doc = try Markdown.parse(f.text(f.path, merged.candidate), at: f.path)
        #expect(doc.blocks.map(\.id) == order.map(\.0))
        #expect(doc.blocks.last?.text == "另一段改动")
        #expect(try f.format.validate(merged.candidate).entities[extra]?.parentId == f.module)
    }

    @Test func movesByParentIdentityAndMergesHeaderValues() throws {
        let f = VaultTestKit(), base = try f.make(asset: true)
        var local = base, remote = base
        let renamed = f.unitPath + "/新课次"
        for (path, ref) in base.files where path.hasPrefix(f.lessonPath + "/") {
            local.files[path] = nil
            local.files[renamed + path.dropFirst(f.lessonPath.count)] = ref
        }
        local.files[renamed + "/讲义.md"] = try f.document(title: "本机标题", asset: true)
        remote.files[f.path] = try f.document("远端订正", order: 20, asset: true)
        let result = try f.merged(base, local, remote)
        let index = try f.format.validate(result.candidate)
        #expect(result.conflicts.isEmpty)
        #expect(index.entities[f.lesson]?.directory == renamed)
        #expect(index.entities[f.asset]?.path == renamed + "/附件/原件.txt")
        let document = try Markdown.parse(f.text(renamed + "/讲义.md", result.candidate), at: renamed + "/讲义.md")
        #expect(document.header.title == "本机标题" && document.header.order == 20)
        #expect(document.blocks.first?.text == "远端订正")
        #expect(result.candidate.files[f.path] == nil)
    }

    @Test func overlappingConflictDoesNotBlockOtherLessonOrSilentlyChooseAfterRestart() throws {
        let f = VaultTestKit(), base = try f.make(other: true)
        var local = base, remote = base
        local.files[f.path] = try f.document("左")
        local.files[f.otherPath] = try f.otherDocument("不冲突")
        remote.files[f.path] = try f.document("右", "独立订正")
        let result = try f.merged(base, local, remote)
        let issue = try #require(result.conflicts.first)
        #expect(
            issue.local == local.files[f.path] && issue.remote == remote.files[f.path]
                && issue.base == base.files[f.path])
        #expect(result.candidate.files[f.path] == remote.files[f.path])
        #expect(result.working.files[f.path] == local.files[f.path])
        #expect(result.candidate.files[f.otherPath] == local.files[f.otherPath])
        #expect(!issue.paths.contains(f.otherPath))
        let old = result.rebasedForConflicts(previous: base)
        let restart = try f.merged(old, result.working, result.candidate)
        #expect(restart.conflicts == result.conflicts)
        let chosen = try f.merged(old, result.working, result.candidate, choices: [issue.id: .local])
        #expect(chosen.conflicts.isEmpty)
        let doc = try Markdown.parse(f.text(f.path, chosen.candidate), at: f.path)
        #expect(doc.blocks.map(\.text) == ["左", "独立订正"])
        let incoming = try f.merged(base, local, remote, choices: [issue.id: .remote])
        #expect(incoming.candidate == result.candidate)
        local.files[f.path] = try f.document("过期的选择不能套到这里")
        let stale = try f.merged(base, local, remote, choices: [issue.id: .remote])
        #expect(stale.conflicts.first?.id != issue.id && !stale.conflicts.isEmpty)
        #expect(stale.working.files[f.path] == local.files[f.path])
    }

    @Test func binaryBothCopiesOriginalsWithFreshIdentitiesAndValidReferences() throws {
        let f = VaultTestKit(), base = try f.make(asset: true)
        var local = base, remote = base
        try f.addAsset("新原件甲", to: &local, lfs: true)
        try f.addAsset("新原件乙", to: &remote)
        local = try f.format.updatingAttributes(local)
        let result = try f.merged(base, local, remote)
        let issue = try #require(result.conflicts.first)
        #expect(issue.local == local.files[f.original] && issue.remote == remote.files[f.original])
        let copy = try f.merged(base, local, remote, choices: [issue.id: .both])
        let view = try f.format.validate(copy.candidate)
        #expect(copy.conflicts.isEmpty)
        #expect(view.attachments.count == 2)
        #expect(view.entities.values.filter { $0.kind == "lesson" }.count == 2)
        #expect(view.attachments[f.asset]?.contentHash.hex == Digest.of(Data("新原件乙".utf8)))
        let cloned = try #require(view.attachments.keys.first { $0 != f.asset })
        #expect(view.entities[cloned]?.blob == local.files[f.original])
        #expect(view.attachments[cloned]?.storage.kind == "lfs")
        #expect(view.referenceCount == 2)
        let attributes = try f.text(".gitattributes", copy.candidate)
        #expect(attributes.contains(try #require(view.entities[cloned]?.path)))
    }

    @Test func simultaneousAssetMigrationReusesTheAcceptedUUIDAndTimeKey() throws {
        let f = VaultTestKit(), accepted = UUID()
        let base = try f.empty()
        var local = try f.make(asset: true), remote = local
        try f.addAsset("测试原件", to: &remote, id: accepted)
        var state = Personal()
        let instant = Date(timeIntervalSinceReferenceDate: 117.8125)
        state.eventTimes = ["asset:\(f.lesson)/附件/原件.txt": instant]
        local = try f.format.projectPersonal(state, into: local, scope: .init(), deviceID: f.device)
        let merged = try f.format.merge(
            base: base, local: local, remote: remote, remoteCommit: VaultTestKit.h1, migratingAttachments: true)
        #expect(merged.conflicts.isEmpty)
        let view = try f.format.validate(merged.candidate)
        #expect(view.attachments.keys.sorted(by: { $0.uuidString < $1.uuidString }) == [accepted])
        let migrated = try f.format.applyPersonal(
            from: merged.candidate, to: Personal(), scope: .init(), deviceID: f.device)
        #expect(migrated.eventTimes == state.eventTimes)
        #expect(merged.candidate.files["state/time-overrides/" + accepted.vaultString + ".json"] != nil)
    }

    @Test func independentJSONFieldsMergeUnknownDoubleChangesConflict() throws {
        let f = VaultTestKit(), base = try f.make()
        var local = base, remote = base
        let path = f.lessonPath + "/review.json"
        var l = try VaultWire.fields(f.store.read(try #require(base.files[path])))
        var r = l
        l["extra"] = .object(["col": .number(4)])
        r["order"] = .number(8)
        local.files[path] = try f.store.store(VaultWire.encode(l))
        remote.files[path] = try f.store.store(VaultWire.encode(r))
        let merged = try f.merged(base, local, remote)
        let fields = try VaultWire.fields(Data(f.text(path, merged.candidate).utf8))
        #expect(fields["extra"] == l["extra"] && fields["order"] == .number(8))
        r["extra"] = .object(["other": .flag(true)])
        remote.files[path] = try f.store.store(VaultWire.encode(r))
        #expect(try f.merged(base, local, remote).conflicts.count == 1)
    }
}

extension VaultMergeTests {
    @Test func nativeFirstBlockEditThenHistoryRestoreKeepsMarkersAndOriginalHeader() async throws {
        let f = VaultTestKit()
        let root = VaultTestKit.examples.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/format-edit-\(UUID())")
        let content = root.appendingPathComponent("Content"), home = root.appendingPathComponent("Private")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileTree.ensure(content)
        try FileTree.ensure(home)
        let library = Library(root: content, home: home)
        var baseline = try f.make()
        let source = [
            "<!-- module {\"version\":1,\"id\":\"\(f.module)\",\"title\":\"讲义\",\"foreign\":{\"key\":17}} -->",
            "<!-- block {\"id\":\"\(f.first)\",\"extension\":[1,2,3]} -->",
            "首行原文", "下一行",
            "<!-- block {\"id\":\"\(f.second)\"} -->", "旁边的内容", "",
        ].joined(separator: "\r\n")
        baseline.files[f.path] = try f.store.store(Data(source.utf8))
        for (path, ref) in baseline.files where path.hasPrefix("content/") {
            try FileTree.write(f.store.read(ref), path: String(path.dropFirst(8)), root: content)
        }
        let before = try await library.scan()
        let oldText = try #require(before.catalog.lessons.first?.blocks.first?.text)
        let edited = try await library.edit(
            module: f.module, block: f.first, expected: oldText, text: "新版首行\r\n下一行")
        let changedText = try #require(edited.catalog.lessons.first?.modules.first?.source)
        #expect(Data(changedText.utf8) == Data(source.replacingOccurrences(of: "首行原文", with: "新版首行").utf8))
        let changedFile = try FileTree.readFile(content.appendingPathComponent(String(f.path.dropFirst(8))))
        #expect(changedFile == Data(changedText.utf8))
        var current = baseline
        current.files[f.path] = try f.store.store(changedFile)
        let restored = try f.format.restore(
            snapshot: current, historical: baseline, entityID: f.first,
            baseCommit: VaultTestKit.h1)
        #expect(restored.files[f.path] == baseline.files[f.path])
        #expect(try f.text(f.path, restored) == source)
        #expect(try f.text(f.path, current) == changedText)
    }

    @Test func differentlyEditedUnknownMarkdownKeysRetainBothRawSourcesUntilExplicitChoice() throws {
        let f = VaultTestKit()
        var base = try f.make()
        let source = """
            <!-- module {"version":1,"id":"\(f.module)","vendor":{"offset":1},"title":"题目"} -->
            <!-- block {"id":"\(f.first)","flag":true} -->
            第一题
            <!-- block {"id":"\(f.second)"} -->
            第二题
            """
        base.files[f.path] = try f.store.store(Data(source.utf8))
        var local = base, remote = base
        local.files[f.path] = try f.store.store(
            Data(source.replacingOccurrences(of: "offset\":1", with: "offset\":2").utf8))
        let other = source.replacingOccurrences(of: "offset\":1", with: "offset\":3")
            .replacingOccurrences(of: "第二题", with: "第二题的独立变更")
        remote.files[f.path] = try f.store.store(Data(other.utf8))
        let result = try f.merged(base, local, remote)
        let conflict = try #require(result.conflicts.first)
        #expect(
            conflict.base == base.files[f.path] && conflict.local == local.files[f.path]
                && conflict.remote == remote.files[f.path])
        let preferred = try f.merged(base, local, remote, choices: [conflict.id: .local])
        let text = try f.text(f.path, preferred.candidate)
        #expect(text.contains(#""vendor":{"offset":2}"#))
        #expect(text.contains(#""flag":true"#))
        #expect(text.contains("第二题的独立变更"))
        let doc = try Markdown.parse(text, at: f.path)
        #expect(doc.blocks.map(\.id) == [f.first, f.second])
    }
}
