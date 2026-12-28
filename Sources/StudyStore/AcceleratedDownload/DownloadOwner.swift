import Foundation

/// The app explicitly establishes a scope before a download. Helper processes
/// and tests that have no scope never create a user's download history.
public struct DownloadOwner: Hashable, Sendable {
    @TaskLocal public static var current: DownloadOwner?
    public let bindingID: UUID?
    let key: String
    let directory: URL

    public static func local(profile: String) -> Self {
        Self(profile: profile, libraryID: "LocalDownloads")
    }

    public init(profile: String, libraryID: String, userID: Int64? = nil, bindingID: UUID? = nil) {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(
            profile: profile, libraryID: libraryID, userID: userID, bindingID: bindingID,
            base: support.appendingPathComponent("Review plan/Downloads", isDirectory: true))
    }

    init(profile: String, libraryID: String, userID: Int64?, bindingID: UUID?, base: URL) {
        let fields = [profile, libraryID, userID.map(String.init) ?? "offline", bindingID?.uuidString ?? "unbound"]
        key = Digest.of(Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
        directory = base.appendingPathComponent(key, isDirectory: true)
        self.bindingID = bindingID
    }
}
