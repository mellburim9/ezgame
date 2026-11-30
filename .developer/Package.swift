// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Automaton",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "automaton", targets: ["Automaton"]),
    ],
    targets: [
        // Thin C layer over the private MultitouchSupport.framework (loaded with dlopen at runtime,
        // because private frameworks have no .tbd stubs in the SDK to link against).
        .target(name: "CMultitouch", path: "Sources/CMultitouch"),
        .executableTarget(
            name: "Automaton",
            dependencies: ["CMultitouch"],
            path: "Sources/Automaton",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreText"),
            ]
        ),
    ]
)
