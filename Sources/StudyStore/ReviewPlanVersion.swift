import Foundation

/// The host of a package test or CLI may have its own, unrelated bundle version.
/// Only trust a complete ReviewPlan version tuple, including its beta suffix.
enum ReviewPlanVersion {
    static let packageVersion = "0.2.0"
    static let userAgent: String = {
        #if os(macOS)
        let version = SoftwareVersion(bundleInfo: Bundle.main.infoDictionary ?? [:])?.description ?? packageVersion
        return "ReviewPlan/\(version) (macOS)"
        #else
        return "ReviewPlan/\(packageVersion)"
        #endif
    }()
}
