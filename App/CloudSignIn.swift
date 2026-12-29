import AppKit
import AuthenticationServices
import StudyStore

/// Keep authentication in the system browser and present from the initiating
/// window. No callback is accepted through a generic document-open handler.
@MainActor
final class CloudSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var browser: ASWebAuthenticationSession?
    private var result: CheckedContinuation<URL, Error>?
    private var timeout: Task<Void, Never>?

    private init(window: NSWindow) { self.window = window }

    static func signIn(
        using config: CloudAuthConfiguration, expectedUserID: Int64? = nil,
        present: @escaping @MainActor @Sendable (CloudDevicePrompt) throws -> Void
    ) async throws -> CloudAccount {
        guard config == CloudAuthConfiguration.load() else { throw CloudAuthError.configurationChanged }
        if config.usesDeviceFlow {
            return try await CloudAuth.shared.signInWithDevice(expectedUserID: expectedUserID) { prompt in
                try Task.checkCancellation()
                try present(prompt)
                openDeviceAuthorization()
            }
        }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { throw CloudAuthError.invalidCallback }
        let presenter = CloudSignIn(window: window)
        let start = try await CloudAuth.shared.beginSignIn(expectedContext: config.context)
        do {
            let callback = try await presenter.open(start.authorizationURL, expiresAt: start.expiresAt)
            try Task.checkCancellation()
            return try await CloudAuth.shared.completeSignIn(
                transactionID: start.transactionID, callback: callback, expectedUserID: expectedUserID)
        } catch {
            Task { await CloudAuth.shared.cancelSignIn(start.transactionID) }
            throw error
        }
    }

    @discardableResult static func openDeviceAuthorization() -> Bool {
        // GitHub requires the user to enter the short code in the system
        // browser. Never put either code or a token in a URL or callback.
        NSWorkspace.shared.open(CloudDevicePrompt.verificationURL)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    private func open(_ url: URL, expiresAt: Date) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.result = continuation
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme("reviewplan-auth")) {
                    [weak self] callback, error in
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    Task { @MainActor in self?.finish(callback: callback, cancelled: cancelled) }
                }
                session.presentationContextProvider = self
                self.browser = session
                self.timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, expiresAt.timeIntervalSinceNow))) } catch {
                        return
                    }
                    self?.browser?.cancel()
                    self?.finish(callback: nil, cancelled: false)
                }
                if !session.start() { self.finish(callback: nil, cancelled: false) }
            }
        } onCancel: {
            Task { @MainActor in
                self.browser?.cancel()
                self.finish(callback: nil, cancelled: true)
            }
        }
    }

    private func finish(callback: URL?, cancelled: Bool) {
        timeout?.cancel()
        timeout = nil
        let continuation = result
        result = nil
        browser = nil
        if let callback {
            continuation?.resume(returning: callback)
        } else if cancelled {
            continuation?.resume(throwing: CancellationError())
        } else {
            continuation?.resume(throwing: CloudAuthError.invalidCallback)
        }
    }
}
