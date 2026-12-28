// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
let linuxLibraries: [Target] = [
    .systemLibrary(name: "COpenSSL", pkgConfig: "libcrypto", providers: [.apt(["libssl-dev"])])
]
let linuxDependencies: [Target.Dependency] = [.target(name: "COpenSSL")]
#else
let linuxLibraries: [Target] = []
let linuxDependencies: [Target.Dependency] = []
#endif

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
        .executable(name: "review-plan", targets: ["ReviewCLI"]),
    ],
    targets: linuxLibraries + [
        .target(name: "StudyCore"),
        .target(name: "StudyMath"),
        .target(name: "StudyAtlas", dependencies: ["StudyCore"]),
        .target(name: "StudyCanvas", dependencies: ["StudyMath"]),
        .target(name: "StudyStore", dependencies: ["StudyCore"] + linuxDependencies),
        .executableTarget(name: "ReviewBench", dependencies: ["StudyStore", "StudyAtlas"]),
        .executableTarget(name: "ReviewCLI", dependencies: ["StudyStore", "StudyMath"]),
        .testTarget(name: "StudyAtlasTests", dependencies: ["StudyAtlas", "StudyStore"]),
        .testTarget(name: "StudyCoreTests", dependencies: ["StudyCore"]),
        .testTarget(name: "StudyMathTests", dependencies: ["StudyMath"]),
        .testTarget(name: "StudyCanvasTests", dependencies: ["StudyCanvas"]),
        .testTarget(name: "SyncTests", dependencies: ["StudyStore", "StudyCanvas"]),
        .testTarget(name: "StudyStoreTests", dependencies: ["StudyStore", "StudyCanvas"]),
    ],
    swiftLanguageModes: [.v5]
)
