#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

@Suite struct DeviceFlowTests {
    @Test func directLoginUsesPublicCodeVerifiesIdentityAndNeverOpensBrokerOrSSE() async throws {
        let peer = DevicePeer([.grant(), .pair(), .user()])
        let auth = peer.client()
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.beginSignIn() }
        for endpoint: CloudEndpoint in [
            .start, .cancel, .redeem, .refresh, .acknowledge, .logout, .subscriptions, .events,
        ] {
            #expect(throws: CloudAuthError.configurationChanged) { try endpoint.request(.github) }
        }
        let account = try await AcceleratedDownload.$flow.withValue(DownloadFlow()) {
            try await auth.signInWithDevice(expectedUserID: 740) { prompt in
                MainActor.assertIsolated()
                #expect(
                    prompt
                        == CloudDevicePrompt(
                            userCode: DeviceReply.shortCode, expiresAt: AuthFixture.now.addingTimeInterval(900)))
                #expect(CloudDevicePrompt.verificationURL.absoluteString == "https://github.com/login/device")
                let original = try peer.store.read()
                #expect(original == nil)
            }
        }
        #expect(account.userID == 740)
        #expect(account.login == "fixture")
        #expect(account.credentialContext == CloudAuthConfiguration.github.context)
        #expect(account.expiresAt == AuthFixture.now.addingTimeInterval(28_805))
        #expect(!account.requiresReauthorization)
        let saved = try #require(try peer.store.read())
        try saved.tokens.validate()
        #expect(saved.tokens.generation == 0)
        #expect(saved.tokens.sessionExpiresAt == AuthFixture.epoch + 15_552_005)
        #expect(saved.tokens.refreshExpiresAt == saved.tokens.sessionExpiresAt)
        #expect(saved.awaitingAck == nil && saved.refreshing == nil && saved.needsIdentityProof == nil)
        #expect(saved.sessionID == account.sessionID)
        let reopened = peer.client()
        #expect(try await reopened.account() == account)
        let supplied = try await reopened.accessToken(
            userID: 740, expectedContext: account.credentialContext,
            expectedSessionID: account.sessionID)
        #expect(supplied == "test-access-0")
        let events = await reopened.events(
            userID: 740, subscriptions: [.init(installationID: 7, repositoryID: 1, branch: "main")])
        var kinds = [String]()
        for try await event in events { kinds.append(event.kind) }
        #expect(kinds == ["offline"])
        #expect(await reopened.channels.isEmpty)
        try await reopened.signOut(expectedSessionID: account.sessionID) {
            #expect((try? peer.store.read()) == nil)
        }
        #expect(try peer.store.read() == nil)
        #expect(peer.clock.delays == [5])
        #expect(await peer.routes == [.grant, .poll, .identity])
    }

    @Test func pollingRespectsMinimumIntervalSlowDownAndTransientBackoff() async throws {
        let peer = DevicePeer([
            .grant(["interval": 3]), .error("authorization_pending"), .error("slow_down"),
            .json(["error": "slow_down", "interval": 17]), .json(["error": "slow_down", "interval": 2]),
            .failure(.offline), .raw(Data(), status: 503), .error("authorization_pending", status: 400), .pair(),
            .user(),
        ])
        let account = try await peer.client().signInWithDevice { _ in }
        #expect(peer.clock.delays == [3, 3, 8, 17, 22, 44, 60, 22])
        #expect(account.expiresAt == peer.clock.now.addingTimeInterval(28_800))
        #expect(await peer.routes.filter { $0 == .poll }.count == 8)
    }

    @Test func deviceDeadlineCoversRequestAndStopsBeforePollingAgain() async throws {
        let peer = DevicePeer([.grant(["expires_in": 12]), .error("authorization_pending"), .error("slow_down")])
        await #expect(throws: CloudAuthError.deviceExpired) { try await peer.client().signInWithDevice { _ in } }
        #expect(peer.clock.delays == [5, 5, 2])
        #expect(await peer.routes == [.grant, .poll, .poll])
        #expect(try peer.store.read() == nil)

        let gate = DeviceGate()
        defer { gate.release() }
        let late = DevicePeer([.grant().paused(gate)])
        let login = Task {
            try await late.client().signInWithDevice { _ in Issue.record("Expired code reached the UI") }
        }
        try await gate.awaitRequest()
        late.clock.advance(900)
        gate.release()
        await #expect(throws: CloudAuthError.deviceExpired) { try await login.value }
        #expect(late.clock.delays.isEmpty)
        #expect(try late.store.read() == nil)
    }

    @Test func invalidGrantsNeverReachTheUIOrPollingEndpoint() async throws {
        let changes: [[String: Any]] = [
            ["verification_uri": "https://github.com.invalid/login/device"],
            ["verification_uri": "https://github.com/login/device?next=unexpected"],
            ["device_code": String(repeating: "x", count: 39)], ["device_code": String(repeating: "?", count: 40)],
            ["user_code": "AAAA-123\n"], ["user_code": "ABCD1234"], ["user_code": "abcd-1234"],
            ["interval": 0], ["interval": 301], ["expires_in": 3601], ["expires_in": 5],
        ]
        for invalid in changes {
            let peer = DevicePeer([.grant(invalid)])
            await #expect(throws: CloudAuthError.deviceCodeInvalid) {
                try await peer.client().signInWithDevice { _ in Issue.record("Invalid code was presented") }
            }
            #expect(await peer.routes == [.grant])
            #expect(try peer.store.read() == nil)
        }
    }

    @Test func endpointFailuresAreSanitizedAndDoNotTriggerAPoll() async throws {
        let valid = try DeviceReply.grant().result.get().data
        let oversized = valid + Data(repeating: 32, count: 65_537 - valid.count)
        let cases: [(DeviceReply, CloudAuthError)] = [
            (.failure(.offline), .deviceUnavailable), (.failure(.unsafeRoute), .invalidResponse),
            (.raw(valid, status: 302), .invalidResponse), (.raw(valid, status: 503), .deviceUnavailable),
            (.raw(valid, status: 429), .rateLimited), (.raw(valid, type: "text/html"), .invalidResponse),
            (.raw(valid, length: valid.count + 1), .invalidResponse),
            (.raw(oversized), .invalidResponse), (.raw(Data("{}".utf8)), .invalidResponse),
            (.error("device_flow_disabled", status: 400), .deviceDisabled),
            (.error("incorrect_client_credentials", status: 401), .deviceRegistration),
            (.error("invalid_client", status: 404), .deviceRegistration),
            (.error("unknown_error"), .invalidResponse),
        ]
        for (reply, expected) in cases {
            let peer = DevicePeer([reply])
            do {
                _ = try await peer.client().signInWithDevice { _ in Issue.record("Unexpected prompt") }
                Issue.record("An invalid grant was accepted")
            } catch let error as CloudAuthError {
                #expect(error == expected)
                #expect(!error.localizedDescription.contains("synthetic-detail-never-display"))
            }
            #expect(await peer.routes == [.grant])
            #expect(try peer.store.read() == nil)
        }
    }

    @Test func errorAndSuccessFieldsCannotCoexistInDeviceResponses() async throws {
        let denied = DevicePeer([.grant(["error": "access_denied"]), .pair(), .user()])
        let malformed = DevicePeer([
            .grant(), .pair(0, ["error": "access_denied", "interval": "wrong-type"]), .user(),
        ])
        for peer in [denied, malformed] {
            do {
                _ = try await peer.client().signInWithDevice { _ in }
                Issue.record("An OAuth error was interpreted as a successful login")
            } catch let error as CloudAuthError {
                #expect([CloudAuthError.deviceDenied, .invalidResponse, .deviceCodeInvalid].contains(error))
            }
            let empty = try peer.store.read() == nil
            #expect(empty)
        }
        #expect(await denied.routes == [.grant])
        #expect(await malformed.routes == [.grant, .poll])
    }

    @Test func deniedExpiredOrMalformedTokenResponsesCannotReplaceThePriorSession() async throws {
        let cases: [(DeviceReply, CloudAuthError)] = [
            (.error("access_denied", status: 403), .deviceDenied), (.error("expired_token"), .deviceExpired),
            (.error("incorrect_device_code"), .deviceExpired), (.error("invalid_grant"), .reauthorizationRequired),
            (.error("unknown_error"), .invalidResponse), (.raw(Data(), status: 429), .rateLimited),
            (.json(["error": "slow_down", "interval": 0]), .invalidResponse),
            (.json(["error": "slow_down", "interval": 3601]), .invalidResponse),
            (.pair(0, ["token_type": "basic"]), .invalidResponse),
            (.pair(0, ["refresh_token": "test-access-0"]), .invalidResponse),
            (.pair(0, ["refresh_token": NSNull()]), .invalidResponse),
            (.pair(0, ["access_token": "unsafe\nvalue"]), .invalidResponse),
            (.pair(0, ["expires_in": 0]), .invalidResponse), (.pair(0, ["expires_in": 86_401]), .invalidResponse),
            (.pair(0, ["refresh_token_expires_in": 10]), .invalidResponse),
            (.pair(0, ["refresh_token_expires_in": 31_622_401]), .invalidResponse),
        ]
        for (reply, expected) in cases {
            let old = DevicePeer.credential(lifetime: 500)
            let peer = DevicePeer([.grant(), reply], store: SimulatedKeychain(old))
            await #expect(throws: expected) { try await peer.client().signInWithDevice { _ in } }
            #expect(await peer.routes == [.grant, .poll])
            #expect(try peer.store.read() == old)
        }
    }

    @Test func loginNeedsMatchingPositiveNumericIDAndValidLoginEvenWithValidTokens() async throws {
        let cases: [(DeviceReply, CloudAuthError)] = [
            (.user(741), .accountMismatch), (.user(0), .invalidResponse),
            (.user(login: "bad/name"), .invalidResponse),
            (.json(["id": 740]), .invalidResponse), (.failure(.offline), .serviceUnavailable),
            (.json([:], status: 401), .reauthorizationRequired), (.json([:], status: 403), .identityUnavailable),
            (.json([:], status: 404), .identityUnavailable),
        ]
        for (reply, expected) in cases {
            let old = DevicePeer.credential(lifetime: 500)
            let peer = DevicePeer([.grant(), .pair(1), reply], store: SimulatedKeychain(old))
            await #expect(throws: expected) {
                try await peer.client().signInWithDevice(expectedUserID: 740) { _ in }
            }
            #expect(try peer.store.read() == old)
            #expect(await peer.routes == [.grant, .poll, .identity])
        }
    }

    @Test func cancellingThePromptReleasesTheLoginSlot() async throws {
        let peer = DevicePeer([.grant(), .grant(), .pair(), .user()])
        let auth = peer.client()
        await #expect(throws: CancellationError.self) {
            try await auth.signInWithDevice { _ in throw CancellationError() }
        }
        #expect(peer.clock.delays.isEmpty)
        #expect(try peer.store.read() == nil)
        _ = try await auth.signInWithDevice { _ in }
        #expect(await peer.routes == [.grant, .grant, .poll, .identity])
    }

    @Test(arguments: [0, 1, 2]) func cancelledLoginIgnoresLateResponses(at stage: Int) async throws {
        let gate = DeviceGate()
        defer { gate.release() }
        var script: [DeviceReply] = [.grant(), .pair(), .user()]
        script[stage] = script[stage].paused(gate)
        let peer = DevicePeer(script)
        let auth = peer.client()
        let login = Task { try await auth.signInWithDevice { _ in } }
        try await gate.awaitRequest()
        await #expect(throws: CloudAuthError.signInInProgress) { try await auth.signInWithDevice { _ in } }
        login.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await login.value }
        #expect(try peer.store.read() == nil)
        #expect(await peer.routes.count == stage + 1)
    }

    @Test func lateLoginCannotUndoLogoutChangeProviderOrOverwriteAnotherWindow() async throws {
        for operation in ["logout", "switch", "replace", "expired"] {
            let gate = DeviceGate()
            defer { gate.release() }
            let old = DevicePeer.credential(lifetime: 500)
            let replacement = DevicePeer.credential(session: String(repeating: "z", count: 43))
            let peer = DevicePeer([.grant(), .pair(1), .user().paused(gate)], store: SimulatedKeychain(old))
            let auth = peer.client()
            let login = Task { try await auth.signInWithDevice { _ in } }
            try await gate.awaitRequest()
            switch operation {
            case "logout": try await auth.signOut()
            case "switch": peer.clock.config = AuthFixture.deployment
            case "replace": try peer.store.replace(old, with: replacement)
            default: peer.clock.advance(900)
            }
            gate.release()
            if operation == "logout" {
                await #expect(throws: CancellationError.self) { try await login.value }
                #expect(try peer.store.read() == nil)
            } else {
                let expected: CloudAuthError = operation == "expired" ? .deviceExpired : .configurationChanged
                await #expect(throws: expected) { try await login.value }
                #expect(try peer.store.read() == (operation == "replace" ? replacement : old))
            }
        }
    }

    @Test func concurrentExpiryAndRejectedTokenJoinOneVerifiedRotation() async throws {
        let gate = DeviceGate()
        defer { gate.release() }
        let old = DevicePeer.credential()
        let peer = DevicePeer([.pair(1).paused(gate), .user()], store: SimulatedKeychain(old))
        let auth = peer.client()
        let first = Task {
            try await AcceleratedDownload.$flow.withValue(DownloadFlow()) {
                try await auth.accessToken(userID: 740)
            }
        }
        try await gate.awaitRequest()
        let held = try #require(try peer.store.read())
        #expect(held.refreshing != nil)
        #expect(held.deviceRefreshStarted == AuthFixture.epoch)
        #expect(held.tokens.generation == 0)
        let others = (0..<24).map { index in
            Task {
                try await auth.accessToken(
                    userID: 740, rejectedToken: index.isMultiple(of: 2) ? old.tokens.accessToken : nil,
                    expectedContext: old.context, expectedSessionID: old.sessionID)
            }
        }
        gate.release()
        for request in [first] + others {
            let result = try await request.value
            #expect(result == "test-access-1")
        }
        let saved = try #require(try peer.store.read())
        #expect(saved.tokens.generation == 1)
        #expect(saved.sessionID == old.sessionID)
        #expect(saved.refreshing == nil && saved.awaitingAck == nil)
        #expect(saved.deviceRefreshStarted == nil && saved.needsIdentityProof == nil)
        #expect(await peer.routes == [.refresh, .identity])
    }

    @Test func secondClientReadsTheReservationBeforeTheFirstCanFinishItsExchange() async throws {
        struct SecondReader: CloudCredentialStore {
            let base: SimulatedKeychain
            let exchange: DeviceGate

            func read() throws -> CloudCredential? {
                let snapshot = try base.read()
                exchange.release()
                return snapshot
            }

            func replace(_ expected: CloudCredential?, with next: CloudCredential?) throws {
                try base.replace(expected, with: next)
            }
        }
        let gate = DeviceGate()
        defer { gate.release() }
        let store = SimulatedKeychain(DevicePeer.credential())
        let owner = DevicePeer([.pair(1).paused(gate), .user()], store: store)
        let other = DevicePeer([], store: SecondReader(base: store, exchange: gate))
        let first = Task { try await owner.client().accessToken(userID: 740) }
        try await gate.awaitRequest()
        let reader = other.client()
        let joined: String
        do {
            joined = try await reader.accessToken(userID: 740)
        } catch CloudAuthError.refreshInProgress {
            // A process can briefly see the new generation before its identity is confirmed.
            _ = try await first.value
            joined = try await reader.accessToken(userID: 740)
        }
        let rotated = try await first.value
        #expect(joined == rotated && rotated == "test-access-1")
        #expect(await owner.routes == [.refresh, .identity])
        #expect(await other.routes.isEmpty)
    }

    @Test func afterRefreshAnOfflineIdentityCheckIsRetriedWithoutReusingRefreshToken() async throws {
        let old = DevicePeer.credential(lifetime: 500)
        let peer = DevicePeer(
            [.pair(1), .failure(.offline), .failure(.offline), .user()], store: SimulatedKeychain(old))
        let auth = peer.client()
        await #expect(throws: CloudAuthError.serviceUnavailable) {
            try await auth.accessToken(userID: 740, rejectedToken: old.tokens.accessToken)
        }
        let pending = try #require(try peer.store.read())
        #expect(pending.needsIdentityProof == true)
        #expect(pending.tokens.generation == 1)
        #expect(pending.sessionID == old.sessionID)
        #expect(pending.refreshing == nil && !pending.mustReconnect)
        await #expect(throws: CloudAuthError.serviceUnavailable) { try await auth.accessToken(userID: 740) }
        #expect(try peer.store.read() == pending)
        let restarted = peer.client()
        let token = try await restarted.accessToken(
            userID: 740, expectedContext: old.context, expectedSessionID: old.sessionID)
        #expect(token == "test-access-1")
        #expect(try peer.store.read()?.needsIdentityProof == nil)
        #expect(await peer.routes == [.refresh, .identity, .identity, .identity])
    }

    @Test func wrongIdentityOrRevokedPairRequiresNewLoginAndBlocksAllLaterReads() async throws {
        let cases: [(DeviceReply, CloudAuthError)] = [
            (.user(999), .accountMismatch), (.json([:], status: 401), .reauthorizationRequired),
        ]
        for (reply, expected) in cases {
            let peer = DevicePeer([.pair(1), reply], store: SimulatedKeychain(DevicePeer.credential()))
            await #expect(throws: expected) { try await peer.client().accessToken(userID: 740) }
            #expect(try await peer.client().account()?.requiresReauthorization == true)
            await #expect(throws: CloudAuthError.reauthorizationRequired) {
                try await peer.client().accessToken(userID: 740)
            }
            #expect(await peer.routes == [.refresh, .identity])
        }
    }

    @Test func lostAmbiguousOrRejectedRefreshCannotBeReplayedEvenAfterRestart() async throws {
        let cases: [DeviceReply] = [
            .failure(.offline), .raw(Data(), status: 502), .error("bad_refresh_token", status: 400),
            .error("authorization_pending"), .pair(1, ["access_token": "test-access-0"]),
            .pair(1, ["refresh_token": "test-refresh-0"]),
        ]
        for reply in cases {
            let peer = DevicePeer([reply], store: SimulatedKeychain(DevicePeer.credential()))
            for _ in 0..<2 {
                await #expect(throws: CloudAuthError.reauthorizationRequired) {
                    try await peer.client().accessToken(userID: 740)
                }
            }
            #expect(try peer.store.read()?.mustReconnect == true)
            #expect(await peer.routes == [.refresh])
        }
    }

    @Test func throttledRefreshReleasesReservationAndCanRetry() async throws {
        let old = DevicePeer.credential()
        let peer = DevicePeer([.raw(Data(), status: 429), .pair(1), .user()], store: SimulatedKeychain(old))
        let auth = peer.client()
        await #expect(throws: CloudAuthError.rateLimited) { try await auth.accessToken(userID: 740) }
        #expect(try peer.store.read() == old)
        let token = try await auth.accessToken(userID: 740)
        #expect(token == "test-access-1")
        #expect(await peer.routes == [.refresh, .refresh, .identity])
    }

    @Test func expiredRefreshOrStaleReservationTriggersReauthorizationWithoutSending() async throws {
        for reserved in [false, true] {
            var record = DevicePeer.credential()
            if reserved {
                record.refreshing = UUID()
                record.deviceRefreshStarted = AuthFixture.epoch
            }
            let peer = DevicePeer([], store: SimulatedKeychain(record))
            peer.clock.advance(reserved ? 91 : 1_001)
            await #expect(throws: CloudAuthError.reauthorizationRequired) {
                try await peer.client().accessToken(userID: 740)
            }
            #expect(try await peer.client().account()?.requiresReauthorization == true)
            #expect(await peer.routes.isEmpty)
        }
    }

    @Test(arguments: [0, 1]) func lateRefreshOrIdentityReplyCannotRecreateDeletedCredentials(at stage: Int)
        async throws
    {
        let gate = DeviceGate()
        defer { gate.release() }
        var script: [DeviceReply] = [.pair(1), .user()]
        script[stage] = script[stage].paused(gate)
        let peer = DevicePeer(script, store: SimulatedKeychain(DevicePeer.credential()))
        let auth = peer.client()
        let refresh = Task { try await auth.accessToken(userID: 740) }
        try await gate.awaitRequest()
        try await auth.signOut()
        gate.release()
        await #expect(throws: CancellationError.self) { try await refresh.value }
        #expect(try peer.store.read() == nil)
        #expect(await peer.routes.count == stage + 1)
    }

    @Test func credentialsAreNotReturnedUnlessTheCorrespondingKeychainWriteSucceeded() async throws {
        let old = DevicePeer.credential()
        for failure in [DeviceWriteFault.Boundary.login, .pair, .proof] {
            let storage = SimulatedKeychain(old)
            let fault = DeviceWriteFault(storage: storage, boundary: failure)
            if failure == .login {
                let peer = DevicePeer([.grant(), .pair(1), .user()], store: fault)
                await #expect(throws: CloudAuthError.keychain) { try await peer.client().signInWithDevice { _ in } }
                #expect(try storage.read() == old)
                continue
            }
            let rotating = DevicePeer([.pair(1), .user()], store: fault)
            await #expect(throws: CloudAuthError.keychain) { try await rotating.client().accessToken(userID: 740) }
            let checkpoint = try #require(try storage.read())
            if failure == .pair {
                #expect(checkpoint.refreshing != nil && checkpoint.tokens.generation == 0)
                #expect(await rotating.routes == [.refresh])
                let reopened = DevicePeer([], store: storage)
                reopened.clock.advance(91)
                await #expect(throws: CloudAuthError.reauthorizationRequired) {
                    try await reopened.client().accessToken(userID: 740)
                }
                #expect(await reopened.routes.isEmpty)
            } else {
                #expect(checkpoint.needsIdentityProof == true && checkpoint.tokens.generation == 1)
                let reopened = DevicePeer([.user()], store: storage)
                let value = try await reopened.client().accessToken(userID: 740)
                #expect(value == "test-access-1")
                #expect(await reopened.routes == [.identity])
            }
        }
    }

    @Test func directReauthenticationChangesSessionAndFencesStaleCallers() async throws {
        let old = DevicePeer.credential(lifetime: 500)
        let peer = DevicePeer(
            [
                .grant(), .pair(1, ["refresh_token": "fixture+percent%with&fields=/value"]), .user(),
                .pair(2), .user(),
            ], store: SimulatedKeychain(old))
        let auth = peer.client()
        let current = try await auth.signInWithDevice(expectedUserID: 740) { _ in }
        #expect(current.sessionID != old.sessionID)
        await #expect(throws: CancellationError.self) {
            try await auth.accessToken(userID: 740, expectedContext: old.context, expectedSessionID: old.sessionID)
        }
        await #expect(throws: CancellationError.self) { try await auth.signOut(expectedSessionID: old.sessionID) }
        let rotated = try await auth.accessToken(
            userID: 740, rejectedToken: "test-access-1", expectedSessionID: current.sessionID)
        #expect(rotated == "test-access-2")
        #expect(try await auth.account()?.sessionID == current.sessionID)
        #expect(await peer.routes == [.grant, .poll, .identity, .refresh, .identity])
    }

    @Test func credentialReadAndReservationFaultsNeverTransmitCredentials() async throws {
        let store = SimulatedKeychain(DevicePeer.credential())
        let peer = DevicePeer([], store: store)
        store.fail(.read)
        await #expect(throws: CloudAuthError.keychain) { try await peer.client().signInWithDevice { _ in } }
        store.fail(.markOperation)
        await #expect(throws: CloudAuthError.keychain) { try await peer.client().accessToken(userID: 740) }
        #expect(try store.read()?.refreshing == nil)
        #expect(await peer.routes.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEW_PLAN_KEYCHAIN_TESTS"] == "1"))
    func isolatedKeychainPersistsPendingProofAcrossReopenAndLogoutRemovesIt() async throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewPlan-Device-\(id)")
        let item = CloudKeychain(account: "Test-Device-\(id)", lock: root.appendingPathComponent("lock"))
        let reopened = CloudKeychain(account: item.account, lock: item.lock)
        defer {
            if let remaining = try? item.read() { try? item.replace(remaining, with: nil) }
            try? FileManager.default.removeItem(at: root)
        }
        #expect(try item.read() == nil)
        let first = DevicePeer([.grant(), .pair(), .user(), .pair(1), .failure(.offline)], store: item)
        let client = first.client()
        let account = try await client.signInWithDevice { _ in }
        await #expect(throws: CloudAuthError.serviceUnavailable) {
            try await client.accessToken(userID: account.userID, rejectedToken: "test-access-0")
        }
        let pending = try #require(try reopened.read())
        #expect(pending.sessionID == account.sessionID)
        #expect(pending.needsIdentityProof == true && pending.tokens.generation == 1)
        let next = DevicePeer([.user()], store: reopened)
        let auth = next.client()
        let token = try await auth.accessToken(userID: account.userID, expectedSessionID: account.sessionID)
        #expect(token == "test-access-1")
        #expect(try item.read()?.needsIdentityProof == nil)
        #expect(await next.routes == [.identity])
        try await auth.signOut()
        #expect(try item.read() == nil)
        #expect(try Data(contentsOf: item.lock).isEmpty)
    }

    @Test func switchingProvidersNeverMigratesOrSendsTheOtherModesCredential() async throws {
        let saved = DevicePeer.credential(lifetime: 600)
        let direct = DevicePeer([], store: SimulatedKeychain(saved))
        let auth = direct.client()
        direct.clock.config = AuthFixture.deployment
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.account() }
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.accessToken(userID: 740) }
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.signInWithDevice { _ in } }
        try await auth.signOut(expectedSessionID: saved.sessionID)
        #expect(try direct.store.read() == nil)
        #expect(await direct.routes.isEmpty)

        let legacy = AuthFixture.credential()
        let broker = DevicePeer([], store: SimulatedKeychain(legacy))
        await #expect(throws: CloudAuthError.configurationChanged) {
            try await broker.client().signInWithDevice { _ in }
        }
        #expect(try broker.store.read() == legacy)
        #expect(await broker.routes.isEmpty)
    }

    @Test func legacyBrokerFileSurvivesDirectSelectionAndKeepsItsOriginalFingerprint() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Device-Config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("CloudConfiguration.json")
        let direct = CloudAuthConfiguration.github
        #expect(direct.usesDeviceFlow && !direct.eventsEnabled && direct.brokerURL == nil)
        #expect(direct.installationURL.absoluteString == "https://github.com/apps/reviewplan/installations/new")
        #expect(try CloudAuthConfiguration.readSelection(at: file) == nil)
        try direct.writeSelection(to: file)
        let fresh = try #require(try CloudAuthConfiguration.readSelection(at: file))
        #expect(fresh.active == direct && fresh.custom == nil)
        let before =
            #"{"brokerURL":"https://BROKER.example.invalid:443/","clientID":"fixture-client","appSlug":"reviewplan-fixture"}"#
        try Data(before.utf8).write(to: file)
        let legacy = try #require(try CloudAuthConfiguration.readSelection(at: file))
        #expect(legacy.active == AuthFixture.deployment && legacy.custom == legacy.active)
        #expect(legacy.active.eventsEnabled)
        let fingerprint =
            "browser-broker-v1\ngithub.com\nfixture-client\nreviewplan-fixture\nhttps://broker.example.invalid"
        #expect(legacy.active.context == Digest.of(Data(fingerprint.utf8)))
        let sameRegistration = try CloudAuthConfiguration(
            brokerURL: AuthFixture.service, clientID: direct.clientID, appSlug: direct.appSlug)
        #expect(sameRegistration.context != direct.context)
        for _ in 0..<2 {
            try direct.writeSelection(to: file)
            let current = try #require(try CloudAuthConfiguration.readSelection(at: file))
            #expect(current.active == direct && current.custom == legacy.active)
        }
        try legacy.active.writeSelection(to: file)
        let restored = try #require(try CloudAuthConfiguration.readSelection(at: file))
        #expect(restored.active == legacy.active && restored.custom == legacy.custom)
    }

    @Test func internalBuildsAndCommandLineToolsCannotQueryTheProductionKeychainNamespace() {
        let app = "io.github.airanluo-dot.ReviewPlan"
        let service = "synthetic-service"
        let names = [app, app + ".Dev", app + ".Tests", nil].map { id in
            CloudAuthConfiguration.credentialService(service, bundleID: id)
        }
        #expect(names.first == service)
        #expect(Set(names).count == names.count)
        #expect(CloudAuthConfiguration.credentialService(service, bundleID: app + ".unknown") != service)
    }

    @Test func legacyKeychainPayloadDecodesWithoutDeviceFieldsOrSessionChange() async throws {
        struct PreviousRecord: Encodable {
            let context: String
            let tokens: CloudTokenBundle
            let mustReconnect: Bool
        }
        let before = AuthFixture.credential()
        let old = PreviousRecord(context: before.context, tokens: before.tokens, mustReconnect: false)
        let restored = try JSONDecoder().decode(CloudCredential.self, from: JSONEncoder().encode(old))
        #expect(restored.deviceRefreshStarted == nil && restored.needsIdentityProof == nil)
        #expect(restored.sessionID == before.sessionID)
        let peer = DevicePeer([], store: SimulatedKeychain(restored))
        peer.clock.config = AuthFixture.deployment
        let auth = peer.client()
        let token = try await auth.accessToken(
            userID: 740, expectedContext: before.context, expectedSessionID: before.sessionID)
        #expect(token == before.tokens.accessToken)
        #expect(await peer.routes.isEmpty)
    }

    @Test func malformedSelectionsNeverSilentlyChangeProviderOrEraseExistingConfiguration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Device-Config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("CloudConfiguration.json")
        let direct = try JSONEncoder().encode(CloudAuthConfiguration.github)
        let nested = try JSONSerialization.data(withJSONObject: [
            "schema": 1, "useGitHub": true, "custom": try JSONSerialization.jsonObject(with: direct),
        ])
        for invalid in [
            Data(#"{"schema":2,"useGitHub":true}"#.utf8), Data(#"{"schema":1,"useGitHub":false}"#.utf8),
            Data(#"{"clientID":"other-registration","appSlug":"reviewplan","eventsEnabled":false}"#.utf8),
            Data(#"{"brokerURL":"http://invalid.example","clientID":"legacy","appSlug":"custom"}"#.utf8),
            direct, nested, Data(repeating: 32, count: 8_193),
        ] {
            try invalid.write(to: file)
            #expect(throws: (any Error).self) { try CloudAuthConfiguration.readSelection(at: file) }
            #expect(throws: (any Error).self) { try CloudAuthConfiguration.github.writeSelection(to: file) }
            #expect(try Data(contentsOf: file) == invalid)
        }
    }
}
#endif
