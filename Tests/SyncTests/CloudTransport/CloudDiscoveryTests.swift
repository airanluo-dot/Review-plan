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
            if call.route == "POST /user/repos" { return CloudResponse(status: 422) }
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
