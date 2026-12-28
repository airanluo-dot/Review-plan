import Foundation

#if canImport(StudyStore)
import StudyStore
#endif

/// This connection exists only for the duration of an installation. The
/// system resolves the service inside this application's signed bundle.
final class InstallerConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private let channel = NSXPCConnection(serviceName: SoftwareRelease.serviceID)

    func install(envelope: Data, archive: Data, background: Bool, allowBeta: Bool = false) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.lock.withLock { self.continuation = continuation }
            channel.remoteObjectInterface = NSXPCInterface(with: UpdateInstalling.self)
            channel.interruptionHandler = { [weak self] in self?.finish(.interrupted) }
            channel.invalidationHandler = { [weak self] in self?.finish(.interrupted) }
            channel.resume()
            guard
                let installer = channel.remoteObjectProxyWithErrorHandler({ [weak self] _ in
                    self?.finish(.interrupted)
                }) as? UpdateInstalling
            else {
                finish(.interrupted)
                return
            }
            installer.install(envelope, archive: archive, inBackground: background, allowBeta: allowBeta) {
                [self] result in
                finish(result == 0 ? nil : SoftwareUpdateFailure(rawValue: result) ?? .interrupted)
            }
        }
    }

    private func finish(_ issue: SoftwareUpdateFailure?) {
        let current = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { continuation = nil }
            return continuation
        }
        guard let current else { return }
        channel.invalidate()
        if let issue { current.resume(throwing: issue) } else { current.resume() }
    }
}
