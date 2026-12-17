// swift-tools-version:5.9
import PackageDescription

// Pure logic shared with the iOS app. The app compiles Sources/PrompterCore directly
// (it is a synchronized folder in Prompter.xcodeproj); this package exists so the logic
// can be tested with Command Line Tools alone. Run Scripts/test.sh from the repo root.
let package = Package(
    name: "PrompterCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "PrompterCore", path: "Sources/PrompterCore"),
        // Synthetic audio check: `say` the script, recognise it on device, follow it with the Aligner.
        .executableTarget(
            name: "prompter-align-check",
            dependencies: ["PrompterCore"],
            path: "Sources/prompter-align-check"
        ),
        // Command Line Tools ship no XCTest, so the suite is an executable using a shim
        // (Tests/XCTestShim, copied from Notch Reader) and a generated registry.
        .target(name: "XCTest", path: "Tests/XCTestShim"),
        .executableTarget(
            name: "PrompterCoreTests",
            dependencies: ["PrompterCore", "XCTest"],
            path: "Tests/PrompterCoreTests",
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
    ]
)
