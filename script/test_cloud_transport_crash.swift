// An isolated child process. Its parent kills the child during an actual HTTPS
// body, then opens exactly this synthetic staging root in a fresh process.
import Foundation

@testable import StudyStore

private enum Failure: Error { case arguments, checkpoint, collision, publication }

private struct Server: Decodable {
    struct Item: Decodable {
        let oid: String
        let size: Int64
    }
    let port: Int
    let tail: Item
}

@main
private enum DownloadCrashProbe {
    static func main() async {
        do { try await run() } catch let error as Failure {
            print("isolated transfer failed (fixture \(error))")
            exit(1)
        } catch let error as CloudTransportError {
            print("isolated transfer failed (transport \(error))")
            exit(1)
        } catch let error as DownloadJobError {
            print("isolated transfer failed (task \(error))")
            exit(1)
        } catch {
            // No address, credential, folder name or underlying HTTP body.
            print("isolated transfer failed (\(String(describing: type(of: error))))")
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, ["crash", "collide", "resume"].contains(args[2]),
            ["intact", "corrupt", "oversized", "validator"].contains(args[3])
        else { throw Failure.arguments }
        let root = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
        let build = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build", isDirectory: true).resolvingSymlinksInPath()
        guard root.deletingLastPathComponent().path == build.path,
            root.lastPathComponent.hasPrefix("transport-run."),
            root.appendingPathComponent("probe").path
                == URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().path
        else { throw Failure.arguments }
        let phase = args[2], scenario = args[3]
        let mode = phase + "-" + scenario
        let config = try JSONDecoder().decode(
            Server.self, from: Data(contentsOf: root.appendingPathComponent("session.json")))
        let repo = GitHubVaultRepository(
            id: 91, nodeID: "RepoNode91", installationID: 8, userID: 42, owner: "fixture", name: "vault",
            defaultBranch: "main", visibility: "private", canWrite: true, hashAlgorithm: "sha1")
        let client = GitHubCloud(
            userID: 42, token: { _ in "fixture-only-no-credential" },
            wire: try FixtureTLSWire(root: root, port: config.port, scenario: mode), budget: CloudRequestBudget())
        let area = root.appendingPathComponent(scenario, isDirectory: true)
        let owner = DownloadOwner(
            profile: "isolated", libraryID: scenario, userID: 42, bindingID: nil,
            base: area.appendingPathComponent("history"))
        let stage = area.appendingPathComponent("stage", isDirectory: true)
        try FileTree.ensure(stage)
        let output = stage.appendingPathComponent("original")
        guard !FileManager.default.fileExists(atPath: output.path) else { throw Failure.publication }
        let before = try await DownloadHistory.shared.page(owner: owner)
        guard before.damaged == 0 else { throw Failure.checkpoint }
        switch phase {
        case "crash": guard before.entries.isEmpty else { throw Failure.checkpoint }
        case "collide":
            guard before.entries.count == 1, before.entries.first?.state == .running else {
                throw Failure.collision
            }
        case "resume":
            guard before.entries.count == 1, before.entries.first?.state == .interrupted else {
                throw Failure.checkpoint
            }
        default: throw Failure.arguments
        }
        var settings = DownloadSettings()
        settings.files = 1
        settings.automatic = false
        settings.connections = phase == "resume" ? 5 : 3
        try await DownloadBudget.shared.configure(settings)
        let pointer = try LFSPointer(oid: config.tail.oid, size: config.tail.size)
        do {
            try await DownloadOwner.$current.withValue(owner) {
                try await client.downloadLFS(repo, branch: "main", pointer: pointer, to: output)
            }
        } catch DownloadJobError.busy where phase == "collide" {
            print("exclusive task lease preserved")
            return
        }
        let after = try await DownloadHistory.shared.page(owner: owner)
        guard phase == "resume", after.entries.count == 1, after.entries.first?.id == before.entries.first?.id,
            after.entries.first?.state == .completed, after.entries.first?.metrics.received == pointer.size,
            try GitBlobHash.sha256(file: output) == pointer.oid,
            try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["original"]
        else { throw Failure.publication }
        print("interrupted task reopened and verified")
    }
}
