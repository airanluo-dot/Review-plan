import Foundation
import StudyStore

/// All windows attached to one library share this monitor. File events only
/// schedule a scan. The store decides which verified revisions may be queued.
@MainActor
final class CloudDirectoryMonitor {
    typealias Completion = @MainActor (Result<Bool, Error>) -> Void

    private let library: Library
    private let completion: Completion
    private var source: DirectoryEvents?
    private var pending: Task<Void, Never>?
    private var suspended = false
    private var generation: UInt64 = 0

    init?(library: Library, completion: @escaping Completion) {
        self.library = library
        self.completion = completion
        source = DirectoryEvents(url: library.root) { [weak self] in
            Task { @MainActor in self?.notice() }
        }
        guard source != nil else { return nil }
    }

    func suspend() {
        suspended = true
        pending?.cancel()
        pending = nil
    }

    func resume() {
        suspended = false
        notice()
    }

    func stop() {
        suspend()
        source = nil
    }

    private func notice() {
        guard !suspended, source != nil else { return }
        generation &+= 1
        let version = generation
        pending?.cancel()
        pending = Task { [weak self, library] in
            do {
                try await Task.sleep(for: .milliseconds(750))
                let queued = try await library.recordSettledExternalChanges()
                guard !Task.isCancelled, let self, !suspended, self.generation == version else { return }
                completion(.success(queued))
            } catch is CancellationError {
            } catch SyncIssue.changed {
                guard !Task.isCancelled, let self, self.generation == version else { return }
                notice()
            } catch {
                guard !Task.isCancelled, let self, !suspended, self.generation == version else { return }
                completion(.failure(error))
            }
        }
    }

    deinit { pending?.cancel() }
}
