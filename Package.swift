// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "rec-ableton",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "RecAbletonCore", targets: ["RecAbletonCore"]),
        .executable(name: "rec-ableton", targets: ["rec-ableton"]),
        .executable(name: "RecAbletonBar", targets: ["RecAbletonBar"]),
    ],
    targets: [
        .target(
            name: "CAbletonLink",
            path: "Vendor/link",
            exclude: [
                "cmake_include",
                "examples",
                "src",
                "modules/asio-standalone/asio/src",
                "extensions/abl_link/examples",
                "extensions/abl_link/CMakeLists.txt",
                "extensions/abl_link/README.md",
                "extensions/abl_link/abl_link.cmake",
                "CMakeLists.txt",
                "AbletonLinkConfig.cmake",
                "README.md",
                "LICENSE.md",
            ],
            sources: [
                "extensions/abl_link/src/abl_link.cpp"
            ],
            publicHeadersPath: "extensions/abl_link/include",
            cxxSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("extensions/abl_link/include"),
                .headerSearchPath("modules/asio-standalone/include"),
                .headerSearchPath("modules/asio-standalone/asio/include"),
                .define("LINK_PLATFORM_UNIX", to: "1"),
                .define("LINK_PLATFORM_MACOSX", to: "1"),
                .define("ASIO_NO_TYPEID", to: "1"),
                .define("ASIO_STANDALONE", to: "1"),
                .define("ASIO_VERSION_NAMESPACE", to: "link_asio_1_38_2"),
            ],
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        ),
        .target(
            name: "RecAbletonCore",
            dependencies: ["CAbletonLink"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "rec-ableton",
            dependencies: ["RecAbletonCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "RecAbletonBar",
            dependencies: ["RecAbletonCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "rec-ableton-tests",
            dependencies: ["RecAbletonCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
