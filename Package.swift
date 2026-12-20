// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Ripcord",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Ripcord", targets: ["Ripcord"])
    ],
    dependencies: [
        .package(name: "barkit", path: "../BarKit")
    ],
    targets: [
        // The device or domain: detection, protocol, state. No SwiftUI.
        .target(
            name: "RipcordCore",
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
            ]
        ),
        // The model that composes BarKit's services, and the MenuPanel.
        .target(
            name: "RipcordUI",
            dependencies: [
                .product(name: "BarKit", package: "barkit"),
                "RipcordCore",
            ]
        ),
        // The thin app: MenuBarScene plus a MenuBarAppDelegate subclass.
        .executableTarget(
            name: "Ripcord",
            dependencies: ["RipcordUI"]
        ),
        // swift run RenderPreviews <dir>: PNGs of every menu state, light and dark.
        // A developer tool; it is not shipped.
        .executableTarget(
            name: "RenderPreviews",
            dependencies: [
                "RipcordUI",
                .product(name: "BarKitPreviewRender", package: "barkit"),
            ],
            path: "Tools/RenderPreviews"
        ),
        .testTarget(name: "RipcordCoreTests", dependencies: ["RipcordCore"]),
        .testTarget(
            name: "RipcordUITests",
            dependencies: [
                "RipcordUI",
                .product(name: "BarKitTestSupport", package: "barkit"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
