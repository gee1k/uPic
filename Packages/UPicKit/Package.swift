// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "UPicKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "UPicLocalization", targets: ["UPicLocalization"]),
        .library(name: "UPicDomain", targets: ["UPicDomain"]),
        .library(name: "UPicPlugins", targets: ["UPicPlugins"]),
        .library(name: "UPicData", targets: ["UPicData"]),
        .library(name: "UPicEngine", targets: ["UPicEngine"]),
        .library(name: "UPicAutomation", targets: ["UPicAutomation"]),
        .library(name: "UPicUI", targets: ["UPicUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.7.3")
    ],
    targets: [
        .target(name: "CQuickJS", path: "Vendor/CQuickJS", exclude: ["LICENSE", "UPSTREAM.md"],
                publicHeadersPath: "include", cSettings: [.define("_GNU_SOURCE"), .define("CONFIG_VERSION", to: "\"2026-06-04\"")],
                linkerSettings: [.linkedLibrary("z")]),
        .target(name: "UPicLocalization", resources: [.process("Resources")]),
        .target(name: "UPicDomain", dependencies: ["UPicLocalization"]),
        .target(name: "UPicPlugins", dependencies: ["UPicLocalization", "UPicDomain", "CQuickJS",
            .product(name: "SwiftASN1", package: "swift-asn1")]),
        .target(name: "UPicData", dependencies: ["UPicLocalization", "UPicDomain"]),
        .target(name: "UPicEngine", dependencies: ["UPicLocalization", "UPicDomain", "UPicPlugins", "UPicData"]),
        .target(name: "UPicAutomation", dependencies: ["UPicLocalization", "UPicDomain", "UPicData", "UPicEngine"]),
        .target(name: "UPicUI", dependencies: [
            "UPicLocalization", "UPicDomain", "UPicPlugins", "UPicData", "UPicEngine", "UPicAutomation",
            .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts", condition: .when(platforms: [.macOS]))
        ], resources: [.process("Resources")]),
        .testTarget(name: "UPicLocalizationTests", dependencies: ["UPicLocalization"]),
        .testTarget(name: "UPicDomainTests", dependencies: ["UPicLocalization", "UPicDomain"]),
        .testTarget(name: "UPicPluginsTests", dependencies: ["UPicLocalization", "UPicPlugins"]),
        .testTarget(name: "UPicDataTests", dependencies: ["UPicLocalization", "UPicData"]),
        .testTarget(name: "UPicEngineTests", dependencies: ["UPicLocalization", "UPicEngine"]),
        .testTarget(name: "UPicAutomationTests", dependencies: ["UPicLocalization", "UPicDomain", "UPicAutomation"]),
        .testTarget(name: "UPicUITests", dependencies: ["UPicLocalization", "UPicUI",
            .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts", condition: .when(platforms: [.macOS]))
        ])
    ]
)
