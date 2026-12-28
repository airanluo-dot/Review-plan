#if os(macOS)
import Foundation

extension CloudAuth {
    private typealias Sink = AsyncThrowingStream<CloudEvent, Error>.Continuation

    /// Pin the device login as well as the deployment. The same numeric GitHub
    /// user can sign back in with a different App while an old task is queued.
    private struct EventAuthority: Sendable {
        let userID: Int64
        let sessionID: String
        let deployment: CloudAuthConfiguration
        let channel: UUID
        let subscriptions: [CloudSubscription]
    }

    public func events(
        userID: Int64, subscriptions: [CloudSubscription], expectedContext: String? = nil,
        expectedSessionID: String? = nil
    ) -> AsyncThrowingStream<CloudEvent, Error> {
        let (stream, sink) = AsyncThrowingStream<CloudEvent, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(64))
        guard !subscriptions.isEmpty, let deployment = try? config(), deployment.eventsEnabled else {
            sink.yield(.init(kind: "offline"))
            sink.finish()
            return stream
        }
        let channel = UUID()
        let authority: EventAuthority
        do {
            try Task.checkCancellation()
            guard subscriptions.count <= 64,
                subscriptions.allSatisfy({
                    $0.installationID > 0 && $0.repositoryID > 0
                        && (try? GitHubSource(repository: "reviewplan/validation", ref: $0.branch)) != nil
                })
            else { throw CloudAuthError.subscriptionDenied }
            guard expectedContext == nil || expectedContext == deployment.context else {
                throw CloudAuthError.configurationChanged
            }
            let login = try credential(
                for: userID, expectedContext: deployment.context, expectedSessionID: expectedSessionID)
            authority = EventAuthority(
                userID: userID, sessionID: login.sessionID, deployment: deployment,
                channel: channel, subscriptions: subscriptions)
        } catch is CancellationError {
            sink.finish()
            return stream
        } catch {
            sink.finish(throwing: error)
            return stream
        }
        let task = Task {
            do {
                try await listen(authority, sink: sink)
                sink.finish()
            } catch is CancellationError {
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
            channels[channel] = nil
            eventCursors[channel] = nil
        }
        channels[channel] = task
        sink.onTermination = { _ in task.cancel() }
        return stream
    }

    private func validatedChannel(_ authority: EventAuthority) throws -> CloudTokenBundle {
        try Task.checkCancellation()
        guard channels[authority.channel] != nil, try config().eventsEnabled else { throw CancellationError() }
        return try credential(
            for: authority.userID, expectedContext: authority.deployment.context,
            expectedSessionID: authority.sessionID
        ).tokens
    }

    private func listen(_ authority: EventAuthority, sink: Sink) async throws {
        struct Subscribe: Encodable {
            let accessToken: String
            let subscriptions: [CloudSubscription]
        }
        let channel = authority.channel
        let deployment = authority.deployment
        var retry: Int64 = 2
        defer {
            // Logout revokes the whole device session. Otherwise retire only
            // this channel, even if the event preference was just disabled.
            Task {
                guard
                    let current = try? self.credential(
                        for: authority.userID, expectedContext: deployment.context,
                        expectedSessionID: authority.sessionID)
                else { return }
                _ = try? await self.http.call(
                    CloudEndpoint.subscriptions.request(
                        deployment, session: current.tokens.session, channel: channel))
            }
        }
        while !Task.isCancelled {
            var serverDelay: Int64 = 0
            do {
                _ = try validatedChannel(authority)
                let token = try await accessToken(
                    userID: authority.userID, expectedContext: deployment.context,
                    expectedSessionID: authority.sessionID)
                let current = try validatedChannel(authority)
                guard token == current.accessToken else { continue }
                let body = Subscribe(accessToken: token, subscriptions: authority.subscriptions)
                _ = try await http.call(
                    CloudEndpoint.subscriptions.request(
                        deployment, session: current.session, body: body, channel: channel))
                guard try validatedChannel(authority).accessToken == token else { continue }
                let request = try CloudEndpoint.events.request(
                    deployment, session: current.session, channel: channel, cursor: eventCursors[channel])
                let start = ContinuousClock.now
                try await http.stream(request) { [weak self] event, eventID in
                    guard let self else { throw CancellationError() }
                    try await self.deliver(event, id: eventID, to: authority, sink: sink)
                }
                if ContinuousClock.now - start > .seconds(30) { retry = 2 }
            } catch let delay as CloudServiceDelay {
                serverDelay = delay.seconds
            } catch CloudAuthError.rateLimited {
                retry = max(retry, 60)
            } catch CloudAuthError.serviceUnavailable {
                // The independent GitHub poll remains armed.
            } catch CloudAuthError.refreshInProgress {
                retry = max(retry, 5)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                sink.yield(.init(kind: "offline"))
                throw error
            }
            _ = try validatedChannel(authority)
            sink.yield(.init(kind: "offline"))
            try await Task.sleep(for: .seconds(max(retry, serverDelay)) + .milliseconds(Int.random(in: 0..<1000)))
            retry = min(retry * 2, 120)
        }
    }

    /// Eligibility, cursor movement and delivery run on this actor without
    /// suspension. A late stream cannot advance or notify another login.
    private func deliver(_ event: CloudEvent, id: UUID?, to authority: EventAuthority, sink: Sink) throws {
        _ = try validatedChannel(authority)
        switch event.kind {
        case "changed":
            guard let ref = event.ref, let id,
                authority.subscriptions.contains(where: {
                    $0.repositoryID == event.repositoryID
                        && ("refs/heads/" + $0.branch).utf8.elementsEqual(ref.utf8)
                })
            else { throw CloudAuthError.subscriptionDenied }
            eventCursors[authority.channel] = id
        case "resync-required":
            eventCursors[authority.channel] = nil
        case "connected":
            break
        default:
            throw CloudAuthError.invalidResponse
        }
        if case .dropped = sink.yield(event) { sink.yield(.init(kind: "resync-required")) }
    }
}
#endif
