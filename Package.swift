// swift-tools-version: 6.2.3
import PackageDescription

let package = Package(
  name: "macos-hid-mcp",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    // Command plugins: format-source-code, lint-source-code.
    .package(url: "https://github.com/swiftlang/swift-format.git", from: "602.0.0"),
  ],
  targets: [
    .target(name: "Utilities", dependencies: [.product(name: "Logging", package: "swift-log")]),
    // IOKit に依存しない Report Descriptor のパーサーとデコーダー。実機なしでテストできる。
    .target(name: "HIDDescriptor"),
    // MCP ツールの出力（JSON）の組み立て。サーバーと評価ツールで共有する。
    .target(
      name: "HIDFormat",
      dependencies: ["HIDDescriptor", .product(name: "MCP", package: "swift-sdk")]
    ),
    .executableTarget(
      name: "macos-hid-mcp",
      dependencies: [
        .product(name: "MCP", package: "swift-sdk"),
        .product(name: "Logging", package: "swift-log"), "Utilities", "HIDDescriptor", "HIDFormat",
      ],
      linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
    ),
    // LLM が HID Descriptor をどこまで理解できるかを用途別に採点するツール。
    .executableTarget(
      name: "descriptor-eval",
      dependencies: [
        "HIDDescriptor", "HIDFormat", .product(name: "MCP", package: "swift-sdk"),
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .testTarget(
      name: "macos-hid-mcpTests",
      dependencies: [
        "macos-hid-mcp", "Utilities", "HIDDescriptor", "HIDFormat",
        .product(name: "MCP", package: "swift-sdk"), .product(name: "Logging", package: "swift-log"),
      ]
    ),
    .testTarget(
      name: "descriptor-evalTests",
      dependencies: [
        "descriptor-eval", "HIDDescriptor", "HIDFormat", .product(name: "MCP", package: "swift-sdk"),
      ]
    ),
  ]
)
