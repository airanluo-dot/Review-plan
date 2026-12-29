// Only copied into the temporary integration package. The app's real
// request builder, scheduler, signed manifest and installer remain in use.
import Foundation

struct UpdateFlowWire: CloudWire {
    func send(_ request: URLRequest, upload: URL?, sink: CloudSink) async throws -> CloudResponse {
        let root = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        let origin = UpdateChannel.origin, name = UpdateChannel.feedName
        let beta = origin + "download/v0.2.0-beta.10/"
        let betaFlow = Bundle.main.object(forInfoDictionaryKey: "FixtureMode") as? String == "beta-flow"
        let stable = origin + (betaFlow ? "download/v0.1.2/" : "download/v0.2.0/")
        let cdn =
            "https://release-assets.githubusercontent.com/github-production-release-asset/1512006981/"
            + "64849148-ebf6-4101-9e29-642bf6d59962"
        guard request.httpMethod == "GET", upload == nil, request.value(forHTTPHeaderField: "Authorization") == nil,
            request.value(forHTTPHeaderField: "Cookie") == nil
        else { throw SoftwareUpdateFailure.source }
        switch request.url?.absoluteString ?? "" {
        case origin + "latest/download/" + name:
            return CloudResponse(status: 302, headers: ["location": stable + name])
        case stable + name:
            return CloudResponse(status: 302, headers: ["location": cdn + "?stable"])
        case beta + name where betaFlow:
            return CloudResponse(status: 302, headers: ["location": cdn + "?beta"])
        case cdn + "?stable":
            return CloudResponse(
                status: 200, data: try Data(contentsOf: root.appendingPathComponent("stable-feed")))
        case cdn + "?beta" where betaFlow:
            return CloudResponse(status: 200, data: try Data(contentsOf: root.appendingPathComponent("test-feed")))
        case "https://github.com/airanluo-dot/ReviewPlan/releases.atom":
            let version = betaFlow ? "0.2.0-beta.10" : "0.2.0-beta.12"
            let body = """
                <feed xmlns="http://www.w3.org/2005/Atom">
                <entry><link href="\(origin)tag/v\(version)"/></entry>
                <entry><link href="\(origin)tag/v0.2.0-beta.1"/></entry>
                </feed>
                """
            return .init(status: 200, data: Data(body.utf8))
        case (betaFlow
            ? beta + "ReviewPlan-0.2.0-beta.10-macOS27-arm64.zip" : stable + "ReviewPlan-0.2.0-macOS27-arm64.zip"):
            return CloudResponse(status: 302, headers: ["location": cdn + "?archive"])
        case cdn + "?archive":
            let data = try Data(contentsOf: root.appendingPathComponent("test-package"))
            let file: URL
            switch sink {
            case .object(let target, _, _, _): file = target
            case .range:
                guard let probe = AcceleratedDownload.flow?.fallback else { throw SoftwareUpdateFailure.source }
                file = probe.output
            default: throw SoftwareUpdateFailure.manifest
            }
            try data.write(to: file, options: .withoutOverwriting)
            return .init(status: 200)
        default: throw SoftwareUpdateFailure.source
        }
    }
}
