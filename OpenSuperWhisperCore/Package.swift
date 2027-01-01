// swift-tools-version: 6.0
import PackageDescription

// OpenSuperWhisperCore: the transcription core shared by the macOS app and the iPhone app
// (docs/core-extraction.md). A static library, so GRDB, FluidAudio and ggml each exist once per
// process. Swift 5 mode with no upcoming features, because the app compiles that way and moving
// code here must not change isolation or async semantics.
//
// The two binary targets are built by Scripts/build-native.sh, which run.sh calls before
// resolving packages. A fresh clone runs `./run.sh build` (or the script) before opening Xcode,
// otherwise package resolution fails on the missing xcframeworks.
let package = Package(
    name: "OpenSuperWhisperCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "OpenSuperWhisperCore", type: .static,
                 targets: ["OpenSuperWhisperCore", "OSWSenseVoice"]),
    ],
    dependencies: [
        // Same URL and requirement as the app's project, so the workspace resolves one checkout
        // and run.sh keeps patching it.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.5.0"),
    ],
    targets: [
        .binaryTarget(name: "OSWNative", path: "Binaries/OSWNative.xcframework"),
        // tinyASR's C API (libtinyasr.a, Apache-2.0), built in-process by Scripts/build-tinyasr.sh
        // from the pinned upstream commit. macOS arm64+x86_64, iOS arm64, iOS Simulator.
        .binaryTarget(name: "TinyASR", path: "Binaries/TinyASR.xcframework"),
        // macOS only: the vendored sherpa-onnx library has no iOS slice.
        .binaryTarget(name: "SherpaOnnx", path: "Binaries/SherpaOnnx.xcframework"),
        // SenseVoice through sherpa-onnx. Its sources compile to nothing outside Apple Silicon
        // Macs, because onnxruntime, which sherpa needs, ships for arm64 macOS only.
        .target(
            name: "OSWSenseVoice",
            dependencies: [
                .target(name: "SherpaOnnx", condition: .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "OpenSuperWhisperCore",
            dependencies: ["OSWNative", "OSWSenseVoice", "TinyASR",
                           .product(name: "FluidAudio", package: "FluidAudio"),
                           .product(name: "GRDB", package: "GRDB.swift")]
        ),
        // Core tests (docs/core-extraction.md, slice 5). Built and run only through the project's
        // OpenSuperWhisperCoreTests scheme with -clonedSourcePackagesDirPath SourcePackages, so they
        // use the workspace pins and run.sh's package checkouts.
        .testTarget(
            name: "OpenSuperWhisperCoreTests",
            dependencies: ["OpenSuperWhisperCore",
                           .product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Fixtures/recordings-0.13.3.sqlite")],
            linkerSettings: [
                // sherpa (OSWSenseVoice) references OrtGetApiBase on Apple Silicon Macs. The app
                // links onnxruntime itself and the library product never does; here the test
                // bundle is the only image, so it links the vendored dylib and finds it by rpath.
                .unsafeFlags(["-L\(Context.packageDirectory)/../vendor/onnxruntime", "-lonnxruntime",
                              "-Xlinker", "-rpath",
                              "-Xlinker", "\(Context.packageDirectory)/../vendor/onnxruntime"],
                             .when(platforms: [.macOS])),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
