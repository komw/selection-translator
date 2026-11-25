// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SelectionTranslator",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TranslatorCore", targets: ["TranslatorCore"]),
        .executable(name: "SelectionTranslator", targets: ["SelectionTranslator"]),
        .executable(name: "TranslatorSelfTests", targets: ["TranslatorSelfTests"]),
    ],
    targets: [
        .target(name: "TranslatorCore"),
        .target(name: "TranslatorMac", dependencies: ["TranslatorCore"]),
        .executableTarget(name: "SelectionTranslator", dependencies: ["TranslatorCore", "TranslatorMac"]),
        .executableTarget(name: "TranslatorSelfTests", dependencies: ["TranslatorCore", "TranslatorMac"],
                          path: "Tests/TranslatorSelfTests"),
    ],
    swiftLanguageVersions: [.v5]
)
