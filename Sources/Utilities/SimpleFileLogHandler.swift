import Foundation
import Logging

@_silgen_name("swift_demangle") public func _stdlib_demangle(
  mangledName: UnsafePointer<Int8>?,
  mangledNameLength: Int,
  outputBuffer: UnsafeMutablePointer<Int8>?,
  outputBufferLength: UnsafeMutablePointer<Int8>?,
  flags: UInt32
) -> UnsafeMutablePointer<Int8>?

public struct SimpleFileLogConfig: Sendable {
  public let maxFileSize: UInt64
  public let maxBackupCount: Int
  public let isConsoleEnabled: Bool
  public let logLevel: Logger.Level
  public let isStackTraceEnabled: Bool

  public init(
    maxFileSize: UInt64 = 2 * 1024 * 1024,
    maxBackupCount: Int = 5,
    isConsoleEnabled: Bool = true,
    logLevel: Logger.Level = .trace,
    isStackTraceEnabled: Bool = true
  ) {
    self.maxFileSize = maxFileSize
    self.maxBackupCount = max(0, maxBackupCount)
    self.isConsoleEnabled = isConsoleEnabled
    self.logLevel = logLevel
    self.isStackTraceEnabled = isStackTraceEnabled
  }

  public static let `default` = SimpleFileLogConfig()
}

public struct SimpleFileLogHandler: LogHandler {
  public let label: String
  public var logLevel: Logger.Level
  public var metadata = Logger.Metadata()

  private let logFileURL: URL
  private let config: SimpleFileLogConfig

  public init(label: String, fileURL: URL, config: SimpleFileLogConfig = .default) {
    self.label = label
    self.logFileURL = fileURL
    self.config = config
    self.logLevel = config.logLevel

    let dir = fileURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  public func log(event: Logging.LogEvent) {
    let level = event.level
    let message = event.message
    let metadata = event.metadata
    let file = event.file
    let function = event.function
    let line = event.line
    let timestamp = formatDate(Date())
    let category = label.components(separatedBy: ".").last ?? label
    let fileName = (file as NSString).lastPathComponent

    let threadID = String(pthread_mach_thread_np(pthread_self()), radix: 16)
    let threadName = Thread.isMainThread ? "main" : "thread-0x\(threadID)"

    let allMetadata = self.metadata.merging(metadata ?? [:]) { (_, new) in new }
    let metaString =
      allMetadata.isEmpty
      ? "" : " 🏷️ [\(allMetadata.map { "\($0.key): \($0.value)" }.joined(separator: ", "))]"

    var stackString = ""
    if config.isStackTraceEnabled && level >= .error {
      let symbols = Thread.callStackSymbols.dropFirst(5).prefix(10).map { demangle(symbol: $0) }
      stackString = "\n   📌 Stack Trace:\n   " + symbols.joined(separator: "\n   ")
    }

    let levelTag = "[\(level.rawValue.uppercased())]"
    let body =
      "[\(threadName)] [\(category)] \(fileName):\(line) \(function) ➔ \(message)\(metaString)\(stackString)\n"

    // ANSI colors go to the console only; they would corrupt the log file.
    let consoleLine =
      config.isConsoleEnabled
      ? "\(timestamp) \(getEmoji(level)) \(getColor(level))\(levelTag)\u{001B}[0m \(body)" : nil
    let fileLine = "\(timestamp) \(getEmoji(level)) \(levelTag) \(body)"

    writeOutputs(consoleLine: consoleLine, fileLine: fileLine)
  }

  private func demangle(symbol: String) -> String {
    let parts = symbol.components(separatedBy: " ")
    guard let mangled = parts.first(where: { $0.hasPrefix("$s") }) else { return symbol }
    let ptr = _stdlib_demangle(
      mangledName: mangled,
      mangledNameLength: mangled.utf8.count,
      outputBuffer: nil,
      outputBufferLength: nil,
      flags: 0
    )
    if let p = ptr {
      let name = String(cString: p)
      free(p)
      return symbol.replacingOccurrences(of: mangled, with: name)
    }
    return symbol
  }

  private final class OpenLogFiles: @unchecked Sendable {
    static let shared = OpenLogFiles()
    let lock = NSLock()
    var handles: [String: FileHandle] = [:]
  }

  private func writeOutputs(consoleLine: String?, fileLine: String) {
    let store = OpenLogFiles.shared
    store.lock.lock()
    defer { store.lock.unlock() }

    if let consoleLine {
      // Throwing API を使用し、stderr が閉じられた場合 (EPIPE) の Obj-C 例外クラッシュを防ぐ。
      try? FileHandle.standardError.write(contentsOf: Data(consoleLine.utf8))
    }

    let data = Data(fileLine.utf8)
    let fm = FileManager.default
    let key = logFileURL.path

    // 外部からログファイルが削除された場合は古い inode のハンドルを閉じて作り直す。
    if let existing = store.handles[key], !fm.fileExists(atPath: key) {
      try? existing.close()
      store.handles[key] = nil
    }

    let fileHandle: FileHandle
    if let existing = store.handles[key] {
      fileHandle = existing
    } else {
      let dir = logFileURL.deletingLastPathComponent()
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      if !fm.fileExists(atPath: key) { fm.createFile(atPath: key, contents: nil) }
      guard let opened = try? FileHandle(forWritingTo: logFileURL) else {
        try? data.write(to: logFileURL)
        return
      }
      _ = try? opened.seekToEnd()
      store.handles[key] = opened
      fileHandle = opened
    }

    do {
      try fileHandle.write(contentsOf: data)
      let size = try fileHandle.seekToEnd()
      if size > config.maxFileSize {
        // Close before rename. An open descriptor keeps writing to the old inode after the file moves.
        try? fileHandle.close()
        store.handles[key] = nil
        rotateFiles(fm: fm)
      }
    } catch {
      try? fileHandle.close()
      store.handles[key] = nil
    }
  }

  private func rotateFiles(fm: FileManager) {
    guard config.maxBackupCount > 0 else {
      try? fm.removeItem(at: logFileURL)
      return
    }
    for i in (1...config.maxBackupCount).reversed() {
      let src = i == 1 ? logFileURL : logFileURL.appendingPathExtension("\(i-1)")
      let dst = logFileURL.appendingPathExtension("\(i)")
      if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
      if fm.fileExists(atPath: src.path) { try? fm.moveItem(at: src, to: dst) }
    }
  }

  private func formatDate(_ date: Date) -> String {
    let threadDictionary = Thread.current.threadDictionary
    let formatter: DateFormatter
    if let cached = threadDictionary["SimpleFileLogHandler.DateFormatter"] as? DateFormatter {
      formatter = cached
    } else {
      formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
      threadDictionary["SimpleFileLogHandler.DateFormatter"] = formatter
    }
    return formatter.string(from: date)
  }

  private func getEmoji(_ level: Logger.Level) -> String {
    let mapping: [Logger.Level: String] = [
      .trace: "🔍", .debug: "⚙️", .info: "💎", .notice: "🔔", .warning: "⚠️", .error: "🚫",
      .critical: "🔥",
    ]
    return mapping[level] ?? "📝"
  }

  private func getColor(_ level: Logger.Level) -> String {
    let colors: [Logger.Level: String] = [
      .trace: "\u{001B}[38;5;245m", .debug: "\u{001B}[34m", .info: "\u{001B}[32m",
      .notice: "\u{001B}[36m", .warning: "\u{001B}[33m", .error: "\u{001B}[31m",
      .critical: "\u{001B}[41;37m",
    ]
    return colors[level] ?? ""
  }

  public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }
}
