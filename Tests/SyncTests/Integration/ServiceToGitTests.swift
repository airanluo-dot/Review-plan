#if os(macOS)
import Foundation
import StudyCore
import Testing
@testable import StudyStore

/// The URLProtocol instance is unique to this suite. Other broker tests can
/// run at the same time without receiving any of this child's requests.
private final class LinkedBrokerRoute: BrokerBridgeRoute {
    nonisolated(unsafe) static var child: BrokerTestProcess?
    override class var activeProcess: BrokerTestProcess? { child }
}

private struct LinkedDevice {
    let auth: CloudAuth
    let account: CloudAccount
    let lab: Lab
    let service: CloudCoordinator

    static func login(_ child: BrokerTestProcess, wire: LocalGitHubWire) async throws -> Self {
        let auth = CloudAuth(
            store: SimulatedKeychain(), http: CloudBrokerHTTP(protocolClasses: [LinkedBrokerRoute.self]),
            configuration: { AuthFixture.deployment })
        let attempt = try await auth.beginSignIn()
        let reply = try child.send(URLRequest(url: attempt.authorizationURL))
        guard let value = reply["callback"] as? String, let url = URL(string: value) else {
            throw CloudAuthError.invalidCallback
        }
        let account = try await auth.completeSignIn(transactionID: attempt.transactionID, callback: url)
        let id = account.userID, context = account.credentialContext, session = account.sessionID
        let client = GitHubCloud(
            userID: id,
            token: { rejected in
                try await auth.accessToken(
                    userID: id, rejectedToken: rejected,
                    expectedContext: context, expectedSessionID: session)
            }, wire: wire, budget: .init(mutationInterval: 0, minuteBudget: 10_000),
            validateSession: {
                try await auth.validateSession(userID: id, expectedContext: context, expectedSessionID: session)
            })
        let lab = try Lab(MemoryRemote())
        return .init(
            auth: auth, account: account, lab: lab,
            service: CloudCoordinator(library: lab.store, transport: client, userID: id, credentialContext: context)
        )
    }

    func connect() async throws {
        let scopes = try await service.discover()
        let selected = try #require(scopes.repositories.first)
        #expect(selected.eligible && selected.repository.isPrivate && selected.repository.canWrite)
        #expect(scopes.installations.first?.id == selected.repository.installationID)
        let plan = try await service.preview(
            selected.repository, branch: selected.repository.defaultBranch,
            options: .init(events: true, gitThreshold: 1024))
        try await service.connect(plan)
        _ = try await service.synchronize()
    }

    func forceRotation() async throws {
        let prior = try await auth.accessToken(
            userID: account.userID, expectedContext: account.credentialContext,
            expectedSessionID: account.sessionID)
        let current = try await auth.accessToken(
            userID: account.userID, rejectedToken: prior,
            expectedContext: account.credentialContext, expectedSessionID: account.sessionID)
        guard current != prior else { throw CloudAuthError.invalidResponse }
        #expect(try await auth.account()?.sessionID == account.sessionID)
    }

    func consumeHint() async throws -> CloudSummary {
        let binding = try #require(try await lab.store.cloudSummary().binding)
        let channel = CloudSubscription(
            installationID: binding.repository.installationID,
            repositoryID: binding.repository.id, branch: binding.key.branch)
        let stream = await auth.events(
            userID: account.userID, subscriptions: [channel],
            expectedContext: account.credentialContext, expectedSessionID: account.sessionID)
        for try await event in stream {
            if event.kind == "connected" { continue }
            guard event.kind == "changed", event.repositoryID == binding.key.repositoryID,
                event.ref == "refs/heads/" + binding.key.branch
            else { throw CloudAuthError.subscriptionDenied }
            // The signed payload's example SHA is intentionally unrelated to
            // the local Git database. Nothing can install it as a baseline.
            return try await service.synchronize()
        }
        throw CloudAuthError.subscriptionDenied
    }
}

@Test(
    .enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_BROKER_NODE"] != nil),
    .timeLimit(.minutes(2)))
func twoAuthorizedDevicesFromLocalHTTPSLoginThroughGitAndSignedHint() async throws {
    let child = try BrokerTestProcess()
    LinkedBrokerRoute.child = child
    defer { LinkedBrokerRoute.child = nil; child.stop() }
    let git = try IsolatedGit(linkedBroker: true)
    let wire = LocalGitHubWire(
        git,
        credential: { value in
            // This is a pipe to our fixture. The provider accepts credentials
            // issued by this test only. No real GitHub traffic is possible.
            var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
            request.setValue("Bearer " + value, forHTTPHeaderField: "Authorization")
            let result = try child.send(request)
            guard let data = result["data"] as? [String: Any], let id = data["id"] as? NSNumber else {
                return false
            }
            return result["status"] as? Int == 200 && id.int64Value == git.userID
        })
    let first = try await LinkedDevice.login(child, wire: wire)
    let second = try await LinkedDevice.login(child, wire: wire)
    #expect(first.account.userID == second.account.userID)
    #expect(first.account.sessionID != second.account.sessionID)
    try await first.connect()
    try await second.connect()
    try await first.forceRotation()
    let lesson = try await first.lab.seed("条件更新练习")
    let note = "只有合成内容出现在资料库。"
    try await first.lab.edit(lesson, note)
    let file = first.lab.home.deletingLastPathComponent().appendingPathComponent("已核对原件.txt")
    let bytes = Data(String(repeating: "Synthetic study attachment.\n", count: 5600).utf8)
    try bytes.write(to: file)
    _ = try await first.lab.store.attach([file], lesson: lesson.id)
    var entry = ProgressEntry()
    entry.note = "多会话虚构备注"
    _ = try await first.lab.store.record(lesson.id, expected: .init(), value: entry)
    await wire.arm(.advanceThenLose)
    await #expect(throws: CloudTransportError.network) { try await first.service.synchronize() }
    #expect(try await first.lab.store.cloudSummary().pendingBatch)
    let observed = try git.head()
    let received = try await second.consumeHint()
    #expect(received.binding?.confirmedCommit == observed)
    #expect(received.inbox.count == 1)
    #expect(try await second.lab.current().blocks.contains(where: { $0.text == note }))
    #expect(try await second.lab.store.scan().personal.entry(lesson.id) == entry)
    let row = try #require(received.assets.first)
    #expect(row.availability == .remoteOnly && row.isLFS)
    let copy = try await second.service.hydrate(row.id)
    #expect(try Data(contentsOf: copy) == bytes)
    let recovered = try await first.service.synchronize()
    #expect(recovered.binding?.confirmedCommit == observed && !recovered.pendingBatch)
    #expect(await wire.pushes == 1)
    try await first.auth.signOut()
    try await first.lab.edit(first.lab.current(), "只在退出设备上保留这份草稿。")
    await #expect(throws: CloudAuthError.reauthorizationRequired) { try await first.service.synchronize() }
    #expect(try await first.lab.store.cloudSummary().pending.count == 1)
    #expect(try git.head() == observed)
    #expect(try await second.service.synchronize().phase == .synced)
    try await second.auth.signOut()
    try git.run(["fsck", "--strict", "--no-dangling"])
    print(
        "SERVICE_TO_GIT httpsSessions=2 refresh=1 signedHints=1 accepted=1 lostResponseRecovered=true lfsBytes=\(bytes.count) signedOutPending=1 githubLive=false"
    )
}
#endif
