#if os(macOS)
import Foundation
import Testing
@testable import StudyStore

/// Public endpoint readiness only. No real user is asked to authorize, and
/// neither the device code nor the user code is printed, persisted or logged.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_CHECK_DEVICE_ENDPOINT"] == "1"))
func publicDeviceGrantAndFirstPendingResponse() async throws {
    let flow = GitHubDeviceFlow.shared
    let grant = try await flow.start()
    try grant.validate()
    print("DEVICE_ISSUED interval=\(grant.interval) expires_in=\(grant.expires_in)")
    try await Task.sleep(for: .seconds(grant.interval + 1))
    switch try await flow.poll(grant) {
    case .pending: print("DEVICE_PENDING confirmed=true authorized=false persisted=false")
    default: Issue.record("Expected an unclaimed device authorization to be pending")
    }
}
#endif
