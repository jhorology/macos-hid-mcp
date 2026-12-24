// swift-tools-version: 6.2.3
import PackageDescription

let package = Package(
  name: "macos-hid-mcp",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0"),
    // Command plugins: format-source-code, lint-source-code.
    .package(url: "https://github.com/swiftlang/swift-format.git", from: "602.0.0"),
  ],
  targets: [
    .target(name: "Utilities", dependencies: [.product(name: "Logging", package: "swift-log")]),
    // IOKit に依存しない Report Descriptor のパーサーとデコーダー。実機なしでテストできる。
    .target(name: "HIDDescriptor"),
    .executableTarget(
      name: "macos-hid-mcp",
      dependencies: [
        .product(name: "MCP", package: "swift-sdk"),
        .product(name: "Logging", package: "swift-log"), "Utilities", "HIDDescriptor",
      ],
      linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
    ),
    .testTarget(
      name: "macos-hid-mcpTests",
      dependencies: [
        "macos-hid-mcp", "Utilities", "HIDDescriptor", .product(name: "MCP", package: "swift-sdk"),
        .product(name: "Logging", package: "swift-log"),
      ]
    ),
  ]
)
