import Foundation
import Logging
import MCP
import Utilities

let logFileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
  "Library/Logs/macos-hid-mcp/server.log"
)
var logger = Logger(label: "macos-hid-mcp") { label in
  SimpleFileLogHandler(label: label, fileURL: logFileURL)
}
logger.logLevel = .info

let configuration = ToolConfiguration.parse(Array(CommandLine.arguments.dropFirst()))
let server = Server(name: "macos-hid-mcp", version: "0.1.0")
await registerHIDTools(on: server, service: HIDService(), configuration: configuration)

do {
  logger.info(
    "Starting MCP server (stdio)",
    metadata: ["allow_write": "\(configuration.allowWrite)"]
  )
  try await server.start(transport: StdioTransport(logger: logger))
  try await server.waitUntilFinished()
  logger.info("MCP server stopped")
} catch {
  logger.error("MCP server failed: \(error)")
  exit(EXIT_FAILURE)
}
