// swift-tools-version:5.9
import PackageDescription

// Prompter Remote: a Mac window around the Node remote in ../remote. RemoteHost holds everything
// that can be tested without a window (finding node, probing ports, running the server); the app
// target is the AppKit + WebKit shell. Build the app with Scripts/build-mac.sh, test with
// Scripts/test-mac.sh.
let package = Package(
    name: "PrompterRemote",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PrompterRemote", targets: ["PrompterRemote"]),
    ],
    targets: [
        .target(name: "RemoteHost", path: "Sources/RemoteHost"),
        .executableTarget(name: "PrompterRemote", dependencies: ["RemoteHost"], path: "Sources/PrompterRemote"),
        // Command Line Tools ship no XCTest, so the suite is an executable using a shim (copied
        // from Core) and a registry that Scripts/test-mac.sh generates.
        .target(name: "XCTest", path: "Tests/XCTestShim"),
        .executableTarget(
            name: "RemoteHostTests",
            dependencies: ["RemoteHost", "XCTest"],
            path: "Tests/RemoteHostTests"
        ),
    ]
)
