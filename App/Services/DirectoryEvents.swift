import CoreServices
import Foundation

/// File presenters cover coordinated edits. FSEvents also observes atomic
/// renames and plain writes from editors, Git and command-line tools.
final class DirectoryEvents {
    private final class Handler {
        let notify: @Sendable () -> Void
        init(_ notify: @escaping @Sendable () -> Void) { self.notify = notify }
    }
    private let stream: FSEventStreamRef
    private let queue = DispatchQueue(label: "ReviewPlan.directory-events", qos: .utility)

    init?(url: URL, notify: @escaping @Sendable () -> Void) {
        let handler = Handler(notify)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                _ = Unmanaged<Handler>.fromOpaque(ptr).retain()
                return ptr
            },
            release: { ptr in
                if let ptr { Unmanaged<Handler>.fromOpaque(ptr).release() }
            }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents)
        let created = withExtendedLifetime(handler) {
            FSEventStreamCreate(
                nil,
                { _, info, _, _, _, _ in
                    guard let info else { return }
                    Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().notify()
                }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags
            )
        }
        guard let created else { return nil }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else { return nil }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
