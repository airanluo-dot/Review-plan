import Foundation
import Testing

@testable import StudyStore

@Suite struct CloudDiscoveryTests {
    typealias F = RPFixture

    @Test func paginationIntersectsInstallationAndUserPermissions() async throws {
        let wire = RPWire { call in
            switch call.path {
            case "/user/installations":
                #expect(call.value("per_page") == "100")
                let item = call.ordinal == 1 ? F.installation(id: 5, suspended: true) : F.installation()
                return try F.json(
                    ["total_count": 2, "installations": [item]],
                    headers: ["link": "<https://outside.invalid/leak>; rel=\"next\""])
            case "/user/installations/8/repositories":
                #expect(call.value("page") == String(call.ordinal))
                let record = call.ordinal == 1 ? F.record(id: 88, name: "second") : F.record()
                return try F.json(["total_count": 2, "repositories": [record]])
            case "/repos/fixture/second/hash-algorithm":
                return try F.json(["hash_algorithm": "sha256"])
            default: return nil
            }
        }
        let client = F.client(wire)
        let result = try await client.discover()
        #expect(result.installations.count == 2)
        #expect(result.installations.first?.suspended == true)
        #expect(result.repositories.map(\.id) == [88, 91])
        #expect(result.repositories.map(\.canWrite) == [false, true])
        #expect(result.repositories.last == F.repo)
        let unsupported = try #require(result.repositories.first)
        await F.requiredError(.unsupportedHash) { try await client.head(unsupported, branch: "main", etag: nil) }
        #expect(await wire.count("GET /user/installations/5/repositories") == 0)
        #expect(await wire.count("GET /repos/fixture/second/git/ref/heads/main") == 0)
    }

    @Test func emptyInstallationsAndDuplicateOrUnstablePages() async throws {
        let empty = RPWire { call in
            if call.path == "/user/installations" { return try F.json(["total_count": 0, "installations": []]) }
            return nil
        }
        let result = try await F.client(empty).discover()
        #expect(result.installations.isEmpty && result.repositories.isEmpty)
        #expect(await empty.routes == ["GET /user", "GET /user/installations"])
        for unstable in [true, false] {
            let wire = RPWire { call in
                if call.path == "/user/installations" {
                    return try F.json([
                        "total_count": unstable && call.ordinal == 2 ? 3 : 2,
                        "installations": [F.installation()],
                    ])
                }
                return nil
            }
            await F.requiredError(.invalidResponse) { try await F.client(wire).discover() }
            #expect(await wire.count("GET /user/installations") == 2)
        }
    }

    @Test func userInstallationAndRepositoryIdentityCannotBeSubstituted() async throws {
        let account = RPWire { call in
            if call.path == "/user" { return try F.json(["login": "fixture", "id": 41]) }
            return nil
        }
        await F.requiredError(.identityChanged) { try await F.client(account).authorize(F.repo) }
        #expect(await account.routes == ["GET /user"])
        let other = RPWire { call in
            if call.path == "/user/installations/8/repositories" {
                return try F.json(["total_count": 1, "repositories": [F.record(id: 87)]])
            }
            return nil
        }
        await F.requiredError(.identityChanged) {
            try await F.client(other).publish(
                F.repo, branch: "main", before: F.base, after: F.commit, batchID: UUID())
        }
        #expect(await other.count("POST /graphql") == 0)
        let missing = RPWire { call in
            if call.path == "/user/installations/8/repositories" {
                return try F.json(["total_count": 1, "repositories": [F.record(id: 37, name: "different")]])
            }
            return nil
        }
        await F.requiredError(.installationRequired) { try await F.client(missing).commit(F.repo, oid: F.base) }
        #expect(await missing.count("GET /repos/fixture/vault") == 0)
    }

    @Test func renamedRepositoryKeepsIDsAndUsesOnlyAuthorizedNewPath() async throws {
        let wire = RPWire { call in
            switch call.path {
            case "/user/installations/8/repositories":
                return try F.json(["total_count": 1, "repositories": [F.record(name: "renamed")]])
            case "/repos/fixture/renamed": return try F.json(F.record(name: "renamed"))
            case "/repos/fixture/renamed/hash-algorithm": return try F.json(["hash_algorithm": "sha1"])
            case "/repos/fixture/renamed/git/ref/heads/main": return try F.json(F.reference())
            default: return nil
            }
        }
        let client = F.client(wire)
        let current = try await client.authorize(F.repo)
        #expect(current.fullName == "fixture/renamed")
        #expect(current.id == F.repo.id && current.nodeID == F.repo.nodeID)
        #expect(try await client.head(current, branch: "main", etag: nil)?.oid == F.base)
        #expect(await wire.count("GET /repos/fixture/vault") == 0)
    }

    @Test func staleApprovalCannotPublishPrivateContentAfterVisibilityChange() async throws {
        let wire = RPWire { call in
            let record = F.record(visibility: "public")
            switch call.path {
            case "/user/installations/8/repositories":
                return try F.json(["total_count": 1, "repositories": [record]])
            case "/repos/fixture/vault": return try F.json(record)
            default: return nil
            }
        }
        let client = F.client(wire)
        await client.access.store(F.repo)
        await F.requiredError(.visibilityChanged) {
            try await client.createTree(
                F.repo, baseTree: F.oldTree, changes: [.init(path: "state/entry", oid: F.other)])
        }
        await F.requiredError(.visibilityChanged) {
            try await client.publish(F.repo, branch: "main", before: F.base, after: F.commit, batchID: UUID())
        }
        #expect(await wire.count("POST /graphql") == 0)
        #expect(await wire.count("POST /repos/fixture/vault/git/trees") == 0)
    }

    @Test func readOnlyAndAuthFailureNeverTurnIntoWritesOrInfiniteRefresh() async throws {
        let wire = RPWire { call in
            if call.path == "/user/installations" {
                return try F.json(["total_count": 1, "installations": [F.installation(level: "read")]])
            }
            return nil
        }
        let client = F.client(wire)
        let repo = try await client.authorize(F.repo)
        #expect(repo.canWrite == false)
        await F.requiredError(.forbidden) {
            try await client.publish(repo, branch: "main", before: F.base, after: F.commit, batchID: UUID())
        }
        #expect(await wire.count("POST /graphql") == 0)
        let expired = RPWire { call in
            #expect(call.auth == "Bearer " + (call.ordinal == 1 ? "initial-fixture" : "next-fixture"))
            return CloudResponse(status: 401)
        }
        let renew = F.client(expired) { rejected in
            if let rejected {
                #expect(rejected == "initial-fixture")
                return "next-fixture"
            }
            return "initial-fixture"
        }
        await F.requiredError(.unauthorized) { try await renew.discover() }
        #expect(await expired.count("GET /user") == 2)
    }

    @Test func explicitPrivacyAndUncertainCreationRecoverWithoutSecondPost() async throws {
        for privacy in [true, false] {
            let request = CloudCreation(name: "vault", isPrivate: privacy)
            let wire = RPWire { call in
                let row = F.record(visibility: privacy ? "private" : "public", description: request.marker)
                switch call.route {
                case "POST /user/repos":
                    let body = try call.body()
                    #expect(body["private"] as? Bool == privacy)
                    #expect(body["auto_init"] as? Bool == true)
                    #expect(body["hash_algorithm"] as? String == "sha1")
                    #expect(body["description"] as? String == request.marker)
                    #expect(body["name"] as? String == "vault")
                    #expect(body.count == 5)
                    if privacy { throw CloudTransportError.network }
                    return try F.json(row, 201)
                case "GET /user/installations/8/repositories":
                    return try F.json(["total_count": 1, "repositories": [row]])
                case "GET /repos/fixture/vault": return try F.json(row)
                default: return nil
                }
            }
            let client = F.client(wire)
            if privacy {
                await F.requiredError(.creationUncertain) { try await client.create(request) }
            } else {
                #expect(try await client.create(request).isPrivate == false)
            }
            #expect(try await client.recoverCreation(request)?.isPrivate == privacy)
            #expect(await wire.count("POST /user/repos") == 1)
        }
    }

    @Test func rejectNameOnlyRecoveryAndWaitForAutoInitialization() async throws {
        let request = CloudCreation(name: "vault")
        let conflict = RPWire { call in
            if call.route == "POST /user/repos" {
                return try F.json(["errors": [["field": "name", "code": "already_exists"]]], 422)
            }
            return nil
        }
        await F.requiredError(.nameConflict) { try await F.client(conflict).create(request) }
        await F.requiredError(.creationUncertain) { try await F.client(conflict).recoverCreation(request) }
        #expect(await conflict.count("POST /user/repos") == 1)
        let pending = RPWire { call in
            let row = F.record(description: request.marker)
            switch call.route {
            case "POST /user/repos": return try F.json(row, 201)
            case "GET /user/installations/8/repositories":
                return try F.json(["total_count": 1, "repositories": [row]])
            case "GET /repos/fixture/vault": return try F.json(row)
            case "GET /repos/fixture/vault/git/ref/heads/main" where call.ordinal == 1:
                return CloudResponse(status: 409)
            default: return nil
            }
        }
        let client = F.client(pending)
        await F.requiredError(.creationUncertain) { try await client.create(request) }
        #expect(try await client.recoverCreation(request) == F.repo)
        #expect(await pending.count("POST /user/repos") == 1)
    }
}

extension CloudDiscoveryTests {
    private func coordinator(_ lab: Lab, wire: RPWire) -> CloudCoordinator {
        .init(library: lab.store, transport: F.client(wire), userID: F.repo.userID, credentialContext: "fixture")
    }

    @Test func rejectOnlyThePostAndPreserveRateDeadlineAcrossRestart() async throws {
        let lab = try Lab(MemoryRemote())
        let denied = RPWire { call in
            if call.path == "/user/installations" {
                var item = F.installation()
                item["permissions"] = ["contents": "write", "administration": "read"]
                return try F.json(["total_count": 1, "installations": [item]])
            }
            return nil
        }
        let before = coordinator(lab, wire: denied)
        await F.requiredError(.creationPermission) { try await before.create(name: "vault") }
        #expect(await denied.count("POST /user/repos") == 0)
        let pending = try #require(try await before.unfinishedCreations().first)
        #expect(pending.phase == .rejected && pending.rejection == .permission)
        let wire = RPWire { call in
            guard call.route == "POST /user/repos" else { return nil }
            #expect(try call.body()["description"] as? String == pending.request.marker)
            switch call.ordinal {
            case 1: return CloudResponse(status: 403)
            case 2: return try F.json(["errors": [["field": "private", "code": "invalid"]]], 422)
            default: return CloudResponse(status: 429, headers: ["retry-after": "600"])
            }
        }
        let next = coordinator(lab, wire: wire)
        await F.requiredError(.creationPermission) { try await next.create(name: "vault") }
        #expect(try await next.unfinishedCreations().first?.rejection == .permission)
        await F.requiredError(.creationValidation) { try await next.create(name: "vault") }
        #expect(try await next.unfinishedCreations().first?.rejection == .validation)
        do {
            _ = try await next.create(name: "vault")
            Issue.record("A rate rejection must stop creation")
        } catch CloudTransportError.rateLimited(let deadline) {
            let held = try #require(try await next.unfinishedCreations().first)
            #expect(held.rejection == .rateLimit && held.retryAfter == deadline)
            let fresh = RPWire()
            await F.requiredError(.rateLimited(until: deadline)) {
                try await self.coordinator(lab, wire: fresh).create(name: "vault")
            }
            #expect(await fresh.routes.isEmpty)
        }
        #expect(await wire.count("POST /user/repos") == 3)
    }

    @Test func postSucceededButFollowupAuthorizationFailedNeverPostsAgainOrClaimsAReplacement() async throws {
        let lab = try Lab(MemoryRemote())
        let wire = RPWire { call in
            switch call.route {
            case "POST /user/repos":
                let marker = try #require(try call.body()["description"] as? String)
                return try F.json(F.record(description: marker), 201)
            case "GET /user/installations/8/repositories":
                return CloudResponse(status: 403)
            default: return nil
            }
        }
        let engine = coordinator(lab, wire: wire)
        await F.requiredError(.forbidden) { try await engine.create(name: "vault") }
        let item = try #require(try await engine.unfinishedCreations().first)
        #expect(item.phase == .initializing && item.confirmedRepositoryID == F.repo.id)
        let resumed = RPWire { call in
            let other = F.record(id: 107, description: item.request.marker)
            switch call.path {
            case "/user/installations/8/repositories":
                if call.ordinal == 1 { return try F.json(["total_count": 0, "repositories": []]) }
                return try F.json(["total_count": 1, "repositories": [other]])
            case "/repos/fixture/vault": return try F.json(other)
            default: return nil
            }
        }
        let restarted = coordinator(lab, wire: resumed)
        await F.requiredError(.creationUncertain) { try await restarted.create(name: "vault") }
        await F.requiredError(.identityChanged) { try await restarted.create(name: "vault") }
        #expect(await wire.count("POST /user/repos") == 1)
        #expect(await resumed.routes.allSatisfy { $0.hasPrefix("GET ") })
        #expect(try await restarted.unfinishedCreations().first == item)
    }

    @Test func lostResponseAndServerCooldownDoNotImplyDenial() async throws {
        for status in [0, 503] {
            let lab = try Lab(MemoryRemote())
            let wire = RPWire { call in
                if call.route == "POST /user/repos" {
                    if status == 0 { throw CloudTransportError.network }
                    return CloudResponse(status: status, headers: ["retry-after": "120"])
                }
                return nil
            }
            let engine = coordinator(lab, wire: wire)
            await #expect(throws: CloudTransportError.self) { try await engine.create(name: "vault") }
            let pending = try #require(try await engine.unfinishedCreations().first)
            #expect(pending.phase == .uncertain && pending.rejection == nil)
            if status == 0 {
                let hidden = RPWire { call in
                    if call.path == "/user/installations/8/repositories" {
                        return try F.json(["total_count": 0, "repositories": []])
                    }
                    return nil
                }
                await F.requiredError(.creationUncertain) {
                    try await self.coordinator(lab, wire: hidden).create(name: "vault")
                }
                #expect(await hidden.count("POST /user/repos") == 0)
            } else {
                #expect(pending.retryAfter != nil)
            }
        }
    }

    @Test func oneDamagedSlotOrHashResponseDoesNotHideHealthyVaultsOrReadUnauthorizedOnes() async throws {
        for damaged in [false, true] {
            let lab = try Lab(MemoryRemote())
            let manifest = try VaultManifest(displayName: "Fixture").encoded()
            let blob = GitBlobHash.oid(manifest)
            let wire = RPWire { call in
                if call.path == "/user/installations/8/repositories" {
                    var denied = F.record(id: 93, name: "unselected")
                    denied["permissions"] = ["pull": false, "push": false]
                    var item = F.record(id: 92, name: "repair")
                    if damaged, call.ordinal == 1 { item["default_branch"] = 7 }
                    let records = [F.record(), item, denied, F.record(id: 94, name: "last")]
                    return try F.json(["total_count": records.count, "repositories": records])
                }
                if call.path == "/repos/fixture/repair" { return try F.json(F.record(id: 92, name: "repair")) }
                if call.path.hasSuffix("/hash-algorithm") {
                    if !damaged, call.path.contains("/repair/"), call.ordinal == 1 {
                        return CloudResponse(status: 404)
                    }
                    return try F.json(["hash_algorithm": "sha1"])
                }
                if call.path.hasSuffix("/git/ref/heads/main") { return try F.json(F.reference()) }
                if call.path.hasSuffix("/git/commits/" + F.base) { return try F.json(F.gitCommit(F.base)) }
                if call.path.hasSuffix("/git/trees/" + F.newTree) {
                    return try F.json(F.tree(F.newTree, [
                        F.file(VaultManifest.path, oid: blob, size: Int64(manifest.count))
                    ]))
                }
                if call.path.hasSuffix("/git/blobs/" + blob) { return try call.receive(manifest) }
                return nil
            }
            let engine = coordinator(lab, wire: wire)
            let partial = try await engine.discover()
            #expect(partial.repositories.map(\.id) == [91, 94])
            #expect(partial.repositories.allSatisfy { $0.eligible })
            let issue = try #require(partial.issues.first)
            #expect(issue.verifiedName == (damaged ? nil : "fixture/repair"))
            #expect(await wire.count("GET /repos/fixture/repair/hash-algorithm") == (damaged ? 0 : 1))
            let fixed = try await engine.retry(issue, in: partial)
            #expect(fixed.repositories.map(\.id) == [91, 92, 94])
            #expect(fixed.issues.isEmpty && fixed.repositories.allSatisfy(\.eligible))
            #expect(await wire.count("GET /repos/fixture/last/git/ref/heads/main") == 1)
            #expect(await wire.routes.allSatisfy { !$0.contains("unselected") })
        }
    }

    @Test func directoryRejectsGlobalFailuresAndContradictoryEvenWithAnOtherwiseUsableRow() async throws {
        for failure in ["unauthorized", "identity", "unstable", "rate"] {
            let wire = RPWire { call in
                if call.path == "/user/installations/8/repositories" {
                    if failure == "unstable" {
                        let total = call.ordinal == 1 ? 2 : 3
                        return try F.json(["total_count": total, "repositories": [F.record(id: Int64(call.ordinal))]])
                    }
                    var other = F.record(id: 92, name: "other")
                    if failure == "identity" { other["owner"] = ["id": 456, "login": "stranger"] }
                    return try F.json(["total_count": 2, "repositories": [F.record(), other]])
                }
                if call.path == "/repos/fixture/other/hash-algorithm" {
                    return CloudResponse(status: failure == "unauthorized" ? 401 : 429)
                }
                return nil
            }
            let now = Date()
            let client = F.client(wire, budget: .init(mutationInterval: 0, now: { now }))
            let expected: CloudTransportError
            switch failure {
            case "unauthorized": expected = .unauthorized
            case "identity": expected = .identityChanged
            case "unstable": expected = .invalidResponse
            default: expected = .rateLimited(until: now.addingTimeInterval(60))
            }
            await F.requiredError(expected) { try await client.discover() }
            #expect(await wire.routes.allSatisfy { !$0.contains("stranger") })
        }
    }

    @Test func firstFileUsesCreateOnlyContentsAndChecksBranchRace() async throws {
        let manifest = VaultManifest(displayName: "Empty")
        let bytes = try manifest.encoded()
        for race in [false, true] {
            let wire = RPWire { call in
                switch call.route {
                case "GET /repos/fixture/vault/branches":
                    if race { return try F.json([["name": "main", "commit": ["sha": F.other]]]) }
                    return try F.json([])
                case "PUT /repos/fixture/vault/contents/" + VaultManifest.path:
                    let body = try call.body()
                    #expect(Set(body.keys) == ["message", "content"])
                    #expect(body["content"] as? String == bytes.base64EncodedString())
                    return try F.json([
                        "content": ["path": VaultManifest.path, "sha": GitBlobHash.oid(bytes)],
                        "commit": ["sha": F.commit, "parents": []],
                    ], 201)
                default: return nil
                }
            }
            let client = F.client(wire)
            if race {
                await #expect(throws: SyncIssue.stalePreview) {
                    try await client.publishFirstManifest(F.repo, manifest: manifest)
                }
                #expect(await wire.routes.allSatisfy { $0.hasPrefix("GET ") })
            } else {
                #expect(try await client.publishFirstManifest(F.repo, manifest: manifest) == F.commit)
            }
        }
    }
}
