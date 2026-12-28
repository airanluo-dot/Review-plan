#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

@Suite struct CloudAuthTests {
    @Test func safeConfigurationContextAndServiceOrigins() throws {
        for endpoint in [
            "http://wrong.invalid", "https://login@wrong.invalid", "https://wrong.invalid?secret",
            "https://wrong.invalid:8443", "https://wrong.invalid/ticket", "file:///tmp",
            "https://wrong.invalid/#test",
        ] {
            #expect(throws: CloudAuthError.notConfigured) {
                try CloudAuthConfiguration(brokerURL: endpoint, clientID: "id", appSlug: "slug")
            }
        }
        _ = try CloudAuthConfiguration(brokerURL: AuthFixture.service, clientID: "Iv1.fixture", appSlug: "fixture")
        for prefix in ["ghp_", "ghs_", "ghu_", "ghr_", "gho_", "github_pat_"] {
            #expect(throws: CloudAuthError.notConfigured) {
                try CloudAuthConfiguration(
                    brokerURL: AuthFixture.service, clientID: prefix + "not-a-client-id", appSlug: "fixture")
            }
        }
        let initial = AuthFixture.deployment
        let changed = try CloudAuthConfiguration(
            brokerURL: try #require(initial.brokerURL).absoluteString, clientID: initial.clientID,
            appSlug: initial.appSlug,
            eventsEnabled: false)
        #expect(initial.context == changed.context)
        #expect(
            try JSONDecoder().decode(CloudAuthConfiguration.self, from: JSONEncoder().encode(initial)) == initial)
        #expect(
            initial.installationURL.absoluteString == "https://github.com/apps/reviewplan-fixture/installations/new"
        )
        #expect(initial.context.count == 64)
    }

    @Test func missingBrokerAndFailedKeychainNeverCreateSessions() async throws {
        let probe = BrokerProbe()
        let auth = probe.client(config: nil)
        #expect(try await auth.account() == nil)
        await #expect(throws: CloudAuthError.notConfigured) { try await auth.beginSignIn() }
        probe.store.fail(.read)
        await #expect(throws: CloudAuthError.keychain) { try await probe.client().beginSignIn() }
        #expect(await probe.requests.isEmpty)
    }

    @Test func startRejectsSwappedCallbackOriginStateAndExpiry() async {
        for fault in [BrokerProbe.Fault.invalidCallback, .forgedAuthorization, .forgedState, .expired] {
            let auth = BrokerProbe(fault: fault).client()
            await #expect(throws: CloudAuthError.invalidResponse) { try await auth.beginSignIn() }
        }
    }

    @Test func identityGETUsesSharedDownloadBudgetAndFailsClosedOnWrongLengthOrMediaType() async throws {
        for fault in [BrokerProbe.Fault.badType, .badLength, .identityDenied] {
            let probe = BrokerProbe(fault: fault)
            let auth = probe.client()
            let flow = try await auth.beginSignIn()
            let expected: CloudAuthError = fault == .identityDenied ? .identityUnavailable : .invalidResponse
            await #expect(throws: expected) {
                try await auth.completeSignIn(
                    transactionID: flow.transactionID, callback: AuthFixture.callback(flow.transactionID))
            }
            #expect(try probe.store.read() == nil)
            #expect(await probe.requests.last == "/v1/auth/session")
        }
    }

    @Test func callbackCannotBeRedirectedReboundOrReplayed() async throws {
        let probe = BrokerProbe()
        let auth = probe.client()
        let flow = try await auth.beginSignIn()
        await #expect(throws: CloudAuthError.signInInProgress) { try await auth.beginSignIn() }
        let callback = AuthFixture.callback(flow.transactionID)
        let original = callback.absoluteString
        for other in [
            original.replacingOccurrences(of: "reviewplan-auth:", with: "other:"),
            original.replacingOccurrences(of: "github/callback", with: "github/other"),
            original.replacingOccurrences(of: "github/callback", with: "github.invalid/callback"),
            original + "&ticket=" + AuthFixture.ticket, original + "&token=hidden", original + "#fragment",
            AuthFixture.callback(UUID()).absoluteString,
        ] {
            let bad = try #require(URL(string: other))
            await #expect(throws: CloudAuthError.invalidCallback) {
                try await auth.completeSignIn(transactionID: flow.transactionID, callback: bad)
            }
        }
        let account = try await auth.completeSignIn(transactionID: flow.transactionID, callback: callback)
        #expect(account.userID == 740)
        #expect(try probe.store.read()?.tokens.generation == 0)
        await #expect(throws: CloudAuthError.invalidCallback) {
            try await auth.completeSignIn(transactionID: flow.transactionID, callback: callback)
        }
        #expect(await probe.requests == ["/v1/auth/start", "/v1/auth/redeem", "/user"])
    }

    @Test func cancellationAndDifferentIdentityPreservePreviousCredentials() async throws {
        let old = AuthFixture.credential(userID: 712, session: String(repeating: "x", count: 43))
        let probe = BrokerProbe(old)
        let auth = probe.client()
        let flow = try await auth.beginSignIn()
        await auth.cancelSignIn(flow.transactionID)
        await #expect(throws: CloudAuthError.invalidCallback) {
            try await auth.completeSignIn(
                transactionID: flow.transactionID, callback: AuthFixture.callback(flow.transactionID))
        }
        let again = try await auth.beginSignIn()
        await #expect(throws: CloudAuthError.accountMismatch) {
            try await auth.completeSignIn(
                transactionID: again.transactionID, callback: AuthFixture.callback(again.transactionID),
                expectedUserID: 712)
        }
        #expect(try probe.store.read() == old)
        await probe.fail(.otherAccount)
        let identity = try await auth.beginSignIn()
        await #expect(throws: CloudAuthError.accountMismatch) {
            try await auth.completeSignIn(
                transactionID: identity.transactionID, callback: AuthFixture.callback(identity.transactionID))
        }
        #expect(try probe.store.read() == old)
        #expect(await probe.requests.filter { $0 == "/v1/auth/session" }.count == 2)
    }

    @Test func concurrentAccessAnd401JoinASingleRotation() async throws {
        let initial = AuthFixture.credential()
        let probe = BrokerProbe(initial)
        let auth = probe.client()
        await probe.makeSlow()
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<36 {
                group.addTask { try await auth.accessToken(userID: 740, rejectedToken: initial.tokens.accessToken) }
            }
            var seen = Set<String>()
            for try await token in group { seen.insert(token) }
            return seen
        }
        #expect(tokens == [AuthFixture.credential(generation: 1).tokens.accessToken])
        #expect(await probe.upstreamRotations == 1)
        #expect(await probe.operationIDs.count == 1)
        #expect(await probe.acknowledgements == 1)
        #expect(try probe.store.read()?.awaitingAck == nil)
        _ = try await auth.accessToken(userID: 740, rejectedToken: initial.tokens.accessToken)
        #expect(await probe.upstreamRotations == 1)
        await #expect(throws: CloudAuthError.accountMismatch) { try await auth.accessToken(userID: 88) }
    }

    @Test func refreshRecoveryAcrossCrashWindowsBeforeAndAfterKeychainReplacement() async throws {
        for fault in [SimulatedKeychain.Failure.markOperation, .replacePair, .acknowledge] {
            let initial = AuthFixture.credential(lifetime: 10)
            let probe = BrokerProbe(initial)
            probe.store.fail(fault)
            if fault == .acknowledge {
                _ = try await probe.client().accessToken(userID: 740)
                #expect(try probe.store.read()?.tokens.generation == 1)
                #expect(try probe.store.read()?.awaitingAck != nil)
            } else {
                await #expect(throws: CloudAuthError.keychain) { try await probe.client().accessToken(userID: 740) }
                #expect(try probe.store.read()?.tokens == initial.tokens)
                #expect(await probe.acknowledgements == 0)
                #expect(await probe.upstreamRotations == (fault == .markOperation ? 0 : 1))
            }
            probe.store.fail(nil)
            let resumed = probe.client()
            _ = try await resumed.accessToken(userID: 740)
            for _ in 0..<50 {
                if try probe.store.read()?.awaitingAck == nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await probe.upstreamRotations == 1)
            #expect(try probe.store.read()?.tokens.generation == 1)
            #expect(try probe.store.read()?.awaitingAck == nil)
        }
    }

    @Test func lostResponseReusesOperationAndLostAckNeverTriggersASecondRotation() async throws {
        let probe = BrokerProbe(AuthFixture.credential(lifetime: 5), fault: .lostRefreshReply)
        await #expect(throws: CloudAuthError.serviceUnavailable) {
            try await probe.client().accessToken(userID: 740)
        }
        let request = try #require(try probe.store.read()?.refreshing)
        #expect(await probe.operationIDs == [request])
        await probe.fail(.lostAck)
        _ = try await probe.client().accessToken(userID: 740)
        #expect(await probe.operationIDs == [request, request])
        #expect(try probe.store.read()?.awaitingAck == request)
        await probe.fail(nil)
        _ = try await probe.client().accessToken(userID: 740)
        for _ in 0..<50 {
            if try probe.store.read()?.awaitingAck == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await probe.acknowledgements == 2)
        #expect(await probe.upstreamRotations == 1)
        #expect(try probe.store.read()?.awaitingAck == nil)
    }

    @Test func staleOrUncertainRefreshRequiresLoginWithoutRetryStorm() async throws {
        for fault in [BrokerProbe.Fault.otherAccount, .staleGeneration, .rejectedRefresh] {
            let probe = BrokerProbe(AuthFixture.credential(lifetime: 1), fault: fault)
            let auth = probe.client()
            for _ in 0..<3 {
                await #expect(throws: CloudAuthError.reauthorizationRequired) {
                    try await auth.accessToken(userID: 740)
                }
            }
            #expect(try await auth.account()?.requiresReauthorization == true)
            #expect(await probe.upstreamRotations == 1)
            #expect(await probe.acknowledgements == 0)
        }
    }

    @Test func validTokenSurvivesOutageAndUnconfirmedLogoutErasesOnlyLocalSession() async throws {
        let probe = BrokerProbe(AuthFixture.credential(), fault: .offline)
        let auth = probe.client()
        #expect(try await auth.accessToken(userID: 740) == AuthFixture.credential().tokens.accessToken)
        #expect(await probe.requests.isEmpty)
        await #expect(throws: CloudAuthError.serviceUnavailable) { try await auth.beginSignIn() }
        await #expect(throws: CloudAuthError.logoutUnconfirmed) { try await auth.signOut() }
        #expect(try await auth.account() == nil)
        await #expect(throws: CloudAuthError.reauthorizationRequired) { try await auth.accessToken(userID: 740) }
    }

    @Test func credentialAndChannelNeverCrossDeploymentOrAccount() async throws {
        let probe = BrokerProbe(AuthFixture.credential())
        let alternate = try CloudAuthConfiguration(
            brokerURL: "https://other.example.invalid", clientID: "different", appSlug: "reviewplan")
        let auth = probe.client(config: alternate)
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.account() }
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.accessToken(userID: 740) }
        await #expect(throws: CloudAuthError.configurationChanged) { try await auth.beginSignIn() }
        await #expect(throws: CloudAuthError.logoutUnconfirmed) { try await auth.signOut() }
        #expect(await probe.requests.isEmpty)
    }
}
#endif
