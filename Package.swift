// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReviewPlan",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "StudyCore", targets: ["StudyCore"]),
        .library(name: "StudyStore", targets: ["StudyStore"]),
        .library(name: "StudyMath", targets: ["StudyMath"]),
        .library(name: "StudyAtlas", targets: ["StudyAtlas"]),
        .library(name: "StudyCanvas", targets: ["StudyCanvas"]),
        .executable(name: "review-bench", targets: ["ReviewBench"]),
        .executable(name: "review-plan", targets: ["ReviewCLI"])
    ],
    targets: [
        .target(name: "StudyCore"),
        .target(name: "StudyMath"),
        .target(name: "StudyAtlas", dependencies: ["StudyCore"]),
        .target(name: "StudyCanvas", dependencies: ["StudyMath"]),
        .systemLibrary(name: "COpenSSL", pkgConfig: "libcrypto", providers: [.apt(["libssl-dev"])]),
        .target(name: "StudyStore", dependencies: [
            "StudyCore", .target(name: "COpenSSL", condition: .when(platforms: [.linux]))
        ]),
        .executableTarget(name: "ReviewBench", dependencies: ["StudyStore", "StudyAtlas"]),
        .executableTarget(name: "ReviewCLI", dependencies: ["StudyStore", "StudyMath"]),
        .testTarget(name: "StudyAtlasTests", dependencies: ["StudyAtlas", "StudyStore"]),
        .testTarget(name: "StudyCoreTests", dependencies: ["StudyCore"]),
        .testTarget(name: "StudyMathTests", dependencies: ["StudyMath"]),
        .testTarget(name: "StudyCanvasTests", dependencies: ["StudyCanvas"]),
        .testTarget(name: "StudyStoreTests", dependencies: ["StudyStore", "StudyCanvas"])
    ],
    swiftLanguageModes: [.v5]
)

// Local packaging without the Xcode IDE. The executable shares the exact
// application sources, Swift modules and deployment target with ReviewPlan.
#if os(macOS)
package.products.append(.executable(name: "ReviewPlanLocal", targets: ["ReviewPlanLocal"]))
package.targets.append(
    .executableTarget(
        name: "ReviewPlanLocal",
        dependencies: ["StudyCore", "StudyMath", "StudyCanvas", "StudyAtlas", "StudyStore"],
        path: "App",
        exclude: ["ReviewPlan.icon"]
    )
)
#endif
