// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Marque",
    platforms: [.macOS(.v14)],
    targets: [
        // Where a document's stylesheet and the files it links to are found.
        // No AppKit, so it can be tested on its own.
        .target(
            name: "MarqueCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The app. `make` turns the built executable into Marque.app.
        .executableTarget(
            name: "Marque",
            dependencies: ["MarqueCore"],
            // The built-in stylesheets are compiled into the app. There is
            // no file of them on disk to change: what the app shows is what
            // it was built with. See BuiltInStylesheets.swift.
            resources: [
                .embedInCode("Stylesheets/default.css"),
                .embedInCode("Stylesheets/github.css"),
                .embedInCode("Stylesheets/marque.css"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MarqueCoreTests",
            dependencies: ["MarqueCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
