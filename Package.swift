// swift-tools-version: 6.0
import PackageDescription

// AnnotateCore and the session commands of the CLI are portable: they build
// on macOS and Linux. The capture, speech, Drive and app targets
// need Apple frameworks, so they exist only when the host is macOS.

var cliDependencies: [Target.Dependency] = [
    "AnnotateCore",
    .product(name: "ArgumentParser", package: "swift-argument-parser"),
]

var targets: [Target] = [
    .target(name: "AnnotateCore"),
    .testTarget(name: "AnnotateCoreTests", dependencies: ["AnnotateCore"]),
]

var products: [Product] = [
    .library(name: "AnnotateCore", targets: ["AnnotateCore"]),
    .executable(name: "annotate", targets: ["annotate"]),
]

#if os(macOS)
targets += [
    // Screen, system audio and microphone to a recording. Frames for moments.
    .target(name: "AnnotateCapture", dependencies: ["AnnotateCore"]),
    .testTarget(name: "AnnotateCaptureTests", dependencies: ["AnnotateCapture", "AnnotateCore"]),
    // On-device transcription of the audio tracks.
    .target(name: "AnnotateSpeech", dependencies: ["AnnotateCore"]),
    .testTarget(name: "AnnotateSpeechTests", dependencies: ["AnnotateSpeech", "AnnotateCore"]),
    // Meeting detection: window titles and microphone use. Rules are in AnnotateCore.
    .target(name: "AnnotateMeetings", dependencies: ["AnnotateCore"]),
    .testTarget(name: "AnnotateMeetingsTests", dependencies: ["AnnotateMeetings"]),
    // On this Mac: text on the screen (Vision), names and summaries (Apple Intelligence), poster frames.
    .target(name: "AnnotateInsights", dependencies: ["AnnotateCore"]),
    .testTarget(name: "AnnotateInsightsTests", dependencies: ["AnnotateInsights", "AnnotateCore"]),
    // Google sign-in, resumable upload, Drive-folder copy.
    .target(name: "AnnotateDrive", dependencies: ["AnnotateCore"]),
    .testTarget(name: "AnnotateDriveTests", dependencies: ["AnnotateDrive", "AnnotateCore"]),
    // The menu bar app: overlay, floating bar, wheel, onboarding.
    .executableTarget(
        name: "AnnotateApp",
        dependencies: ["AnnotateCore", "AnnotateCapture", "AnnotateSpeech", "AnnotateDrive", "AnnotateMeetings", "AnnotateInsights"]
    ),
    // Offscreen rendering, synthetic mouse, controller and bench tests of the app.
    .testTarget(name: "AnnotateAppTests", dependencies: ["AnnotateApp", "AnnotateCore", "AnnotateDrive"]),
]
targets.append(.testTarget(name: "AnnotateOnboardingTests",
                           dependencies: ["AnnotateApp", "AnnotateCore", "AnnotateDrive"]))
cliDependencies += ["AnnotateCapture", "AnnotateSpeech", "AnnotateDrive", "AnnotateMeetings", "AnnotateInsights"]
products.append(.executable(name: "AnnotateApp", targets: ["AnnotateApp"]))
#endif

targets.append(.executableTarget(name: "annotate", dependencies: cliDependencies))

let package = Package(
    name: "Annotate",
    platforms: [.macOS("26.0")],
    products: products,
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: targets
)
