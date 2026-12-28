// Read-only smoke against this project's own published fictional example.
// No credential source is accepted or consulted. A private checkout must use
// the separate, explicitly authorized isolated integration procedure.
import Foundation
import StudyCore
import StudyStore

@main struct VerifyPublicSource {
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 3, args[1].utf8.count == 40, args[1].allSatisfy(\.isHexDigit) else {
                print("Expected the pinned project commit and its synthetic example directory")
                exit(2)
            }
            let source = try GitHubSource(
                repository: "airanluo-dot/ReviewPlan", ref: args[1], path: "Examples/Starter")
            let expected = try FileTree.read(URL(fileURLWithPath: args[2], isDirectory: true))
            let start = ContinuousClock.now
            let snapshot = try await GitHubClient().download(source, token: nil)
            guard snapshot.revision == args[1], snapshot.files == expected else {
                print("The fixed sample and checkout differ")
                exit(1)
            }
            let catalog = try Catalog(files: snapshot.files)
            let bytes = snapshot.files.values.reduce(0) { $0 + $1.count }
            print(
                "PUBLIC_READ commit=\(snapshot.revision) files=\(snapshot.files.count) entities=\(catalog.identities.count) bytes=\(bytes) elapsed=\(start.duration(to: .now))"
            )
            print("Verified every downloaded byte against the synthetic checkout. Tokens=0 writes=0")
        } catch {
            print("Public sample read failed. \(error.localizedDescription)")
            exit(1)
        }
    }
}
