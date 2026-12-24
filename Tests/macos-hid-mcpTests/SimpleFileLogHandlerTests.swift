import Foundation
import Logging
import Testing
import Utilities

@Suite("SimpleFileLogHandler") struct SimpleFileLogHandlerTests {
  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "macos-hid-mcp-tests-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("writes timestamp with date and rotates files when exceeding maxFileSize")
  func writesAndRotates() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appendingPathComponent("test.log")
    let config = SimpleFileLogConfig(
      maxFileSize: 120,
      maxBackupCount: 2,
      isConsoleEnabled: false,
      logLevel: .info,
      isStackTraceEnabled: false
    )
    var logger = Logger(label: "test.logger") { label in
      SimpleFileLogHandler(label: label, fileURL: logURL, config: config)
    }
    logger.logLevel = .info

    logger.info("first message with enough characters to fill the buffer")
    logger.info("second message that triggers log rotation right away")
    logger.info("third message written to the fresh log file")

    let backup1 = logURL.appendingPathExtension("1")
    #expect(FileManager.default.fileExists(atPath: backup1.path))

    let content = try String(contentsOf: backup1, encoding: .utf8)
    let datePrefixPattern = try Regex(#"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} "#)
    #expect(content.contains(datePrefixPattern))
  }

  @Test("maxBackupCount == 0 rotates without crashing") func zeroBackupsDoesNotCrash() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appendingPathComponent("zero.log")
    let config = SimpleFileLogConfig(
      maxFileSize: 50,
      maxBackupCount: 0,
      isConsoleEnabled: false,
      logLevel: .info,
      isStackTraceEnabled: false
    )
    var logger = Logger(label: "test.zero") { label in
      SimpleFileLogHandler(label: label, fileURL: logURL, config: config)
    }
    logger.logLevel = .info

    logger.info("this line exceeds fifty bytes easily and triggers rotation")
    logger.info("after rotation")

    #expect(!FileManager.default.fileExists(atPath: logURL.appendingPathExtension("1").path))
  }

  @Test("recreates log file after external deletion") func recoversAfterExternalDelete() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let logURL = dir.appendingPathComponent("recreate.log")
    let config = SimpleFileLogConfig(
      maxFileSize: 1024 * 1024,
      maxBackupCount: 1,
      isConsoleEnabled: false,
      logLevel: .info,
      isStackTraceEnabled: false
    )
    var logger = Logger(label: "test.recreate") { label in
      SimpleFileLogHandler(label: label, fileURL: logURL, config: config)
    }
    logger.logLevel = .info

    logger.info("before delete")
    #expect(FileManager.default.fileExists(atPath: logURL.path))

    try FileManager.default.removeItem(at: logURL)
    logger.info("after delete")

    #expect(FileManager.default.fileExists(atPath: logURL.path))
    let content = try String(contentsOf: logURL, encoding: .utf8)
    #expect(content.contains("after delete"))
  }
}
