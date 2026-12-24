import Foundation
import HIDDescriptor
import HIDFormat
import MCP

struct ToolConfiguration: Sendable, Equatable {
  /// write_feature_report / write_output_report を登録するか（起動引数 --allow-write）。
  var allowWrite = false

  static func parse(_ arguments: [String]) -> ToolConfiguration {
    ToolConfiguration(allowWrite: arguments.contains("--allow-write"))
  }
}

enum CaptureLimits {
  static let defaultWaitForFirstMs = 10_000
  static let maxWaitForFirstMs = 60_000
  static let defaultDurationMs = 3_000
  static let maxDurationMs = 30_000
  static let defaultMaxPackets = 100
  static let maxMaxPackets = 1_000
}

private let readOnlyAnnotations: Tool.Annotations = [
  .readOnly, .nonDestructive, .idempotent, .closedWorld,
]
private let captureAnnotations: Tool.Annotations = [.readOnly, .nonDestructive, .closedWorld]
private let writeAnnotations: Tool.Annotations = [.destructive, .closedWorld]

private let deviceIDSchema: Value = [
  "type": "integer", "minimum": 0, "description": "device_id from list_devices",
]
private let reportIDSchema: Value = [
  "type": "integer", "minimum": 0, "maximum": 255,
  "description": "Report ID (0 when the descriptor does not use Report IDs)",
]

// Transport に依存せず、ツール定義と処理を Server に登録する。
func registerHIDTools(
  on server: Server,
  service: any HIDProviding,
  configuration: ToolConfiguration
) async {
  await server.addTool(
    Tool(
      name: "list_devices",
      description: """
        List connected HID devices with vendor/product IDs, usages and report sizes. \
        Keyboards and keypads are listed but blocked from reading.
        """,
      inputSchema: [
        "type": "object",
        "properties": [
          "vendor_id": ["type": "integer", "minimum": 0, "maximum": 0xFFFF],
          "product_id": ["type": "integer", "minimum": 0, "maximum": 0xFFFF],
          "usage_page": ["type": "integer", "minimum": 0, "maximum": 0xFFFF],
          "usage": ["type": "integer", "minimum": 0, "maximum": 0xFFFF],
        ], "additionalProperties": false,
      ],
      annotations: readOnlyAnnotations
    )
  ) { arguments, _ in try await handleListDevices(arguments: arguments, service: service) }

  await server.addTool(
    Tool(
      name: "get_descriptor",
      description: """
        Get a device's HID report descriptor: raw bytes and a parsed table of every \
        input/output/feature report with bit offsets, sizes, logical ranges and usages.
        """,
      inputSchema: [
        "type": "object",
        "properties": [
          "device_id": deviceIDSchema,
          "include_raw": [
            "type": "boolean", "description": "Include the raw descriptor as hex (default true)",
          ],
        ], "required": ["device_id"], "additionalProperties": false,
      ],
      annotations: readOnlyAnnotations
    )
  ) { arguments, _ in try await handleGetDescriptor(arguments: arguments, service: service) }

  await server.addTool(
    Tool(
      name: "read_feature_report",
      description: "Read the current value of a feature report and decode it with the descriptor.",
      inputSchema: [
        "type": "object", "properties": ["device_id": deviceIDSchema, "report_id": reportIDSchema],
        "required": ["device_id", "report_id"], "additionalProperties": false,
      ],
      annotations: readOnlyAnnotations
    )
  ) { arguments, _ in try await handleReadFeatureReport(arguments: arguments, service: service) }

  await server.addTool(
    Tool(
      name: "capture_input",
      description: """
        Record input reports from a device. Recording starts when the first report arrives \
        (waiting up to wait_for_first_ms), then lasts duration_ms or until max_packets. \
        Tell the user what to do on the device (e.g. "rotate the dial right") before calling. \
        Reports are decoded into field values; identical consecutive reports are merged.
        """,
      inputSchema: [
        "type": "object",
        "properties": [
          "device_id": deviceIDSchema,
          "wait_for_first_ms": [
            "type": "integer", "minimum": 0, "maximum": .int(CaptureLimits.maxWaitForFirstMs),
            "description":
              "How long to wait for the first report (default \(CaptureLimits.defaultWaitForFirstMs))",
          ],
          "duration_ms": [
            "type": "integer", "minimum": 1, "maximum": .int(CaptureLimits.maxDurationMs),
            "description":
              "Recording time after the first report (default \(CaptureLimits.defaultDurationMs))",
          ],
          "max_packets": [
            "type": "integer", "minimum": 1, "maximum": .int(CaptureLimits.maxMaxPackets),
            "description":
              "Maximum merged packets to return (default \(CaptureLimits.defaultMaxPackets))",
          ],
          "include_raw": [
            "type": "boolean", "description": "Include each report as hex (default false)",
          ],
          "changes_only": [
            "type": "boolean",
            "description":
              "Return only values that changed from the previous report, plus non-zero relative values (default false)",
          ],
        ], "required": ["device_id"], "additionalProperties": false,
      ],
      annotations: captureAnnotations
    )
  ) { arguments, _ in try await handleCaptureInput(arguments: arguments, service: service) }

  guard configuration.allowWrite else { return }

  for type in [ReportType.feature, .output] {
    await server.addTool(
      Tool(
        name: "write_\(type.rawValue)_report",
        description: """
          Send a \(type.rawValue) report to a device. This changes the device's state. \
          data_hex is the payload without the Report ID byte; the server prepends it when needed.
          """,
        inputSchema: [
          "type": "object",
          "properties": [
            "device_id": deviceIDSchema, "report_id": reportIDSchema,
            "data_hex": [
              "type": "string", "description": "Payload bytes as hex, e.g. \"01 ff 00\"",
            ],
          ], "required": ["device_id", "report_id", "data_hex"], "additionalProperties": false,
        ],
        annotations: writeAnnotations
      )
    ) { arguments, _ in
      try await handleWriteReport(arguments: arguments, type: type, service: service)
    }
  }
}

// MARK: - Handlers

func handleListDevices(
  arguments: [String: Value],
  service: any HIDProviding
) async throws -> CallTool.Result {
  var args = ArgumentReader(arguments)
  var filter = DeviceFilter()
  do {
    filter.vendorID = try args.int("vendor_id", range: 0...0xFFFF)
    filter.productID = try args.int("product_id", range: 0...0xFFFF)
    filter.usagePage = try args.int("usage_page", range: 0...0xFFFF)
    filter.usage = try args.int("usage", range: 0...0xFFFF)
    try args.finish()
  } catch { return .error("\(error)") }

  let devices = await service.listDevices(filter: filter)
  return try jsonResult(["devices": try Value(encoding: devices)])
}

func handleGetDescriptor(
  arguments: [String: Value],
  service: any HIDProviding
) async throws -> CallTool.Result {
  var args = ArgumentReader(arguments)
  let deviceID: UInt64
  let includeRaw: Bool
  do {
    deviceID = try args.deviceID()
    includeRaw = try args.bool("include_raw") ?? true
    try args.finish()
  } catch { return .error("\(error)") }

  return try await withHIDErrors {
    let bytes = try await service.reportDescriptor(id: deviceID)
    var result = descriptorSummary(bytes, includeRaw: includeRaw)
    result["device_id"] = .int(Int(deviceID))
    return try jsonResult(.object(result))
  }
}

func handleReadFeatureReport(
  arguments: [String: Value],
  service: any HIDProviding
) async throws -> CallTool.Result {
  var args = ArgumentReader(arguments)
  let deviceID: UInt64
  let reportID: UInt8
  do {
    deviceID = try args.deviceID()
    reportID = try args.reportID()
    try args.finish()
  } catch { return .error("\(error)") }

  return try await withHIDErrors {
    let parsed = try? ReportDescriptorParser.parse(await service.reportDescriptor(id: deviceID))
    let info = try await service.deviceInfo(id: deviceID)
    let length =
      parsed?.report(type: .feature, id: reportID)?.byteLength(hasReportIDs: parsed!.hasReportIDs)
      ?? info.maxFeatureReportSize ?? 64
    let bytes = try await service.getReport(
      id: deviceID,
      type: .feature,
      reportID: reportID,
      length: length
    )
    var result: [String: Value] = [
      "report_id": .int(Int(reportID)), "length": .int(bytes.count),
      "hex": .string(HexFormat.format(bytes)),
    ]
    if let parsed {
      let decoded = ReportDecoder.decode(bytes, type: .feature, descriptor: parsed)
      result["values"] = valuesObject(decoded.values)
      if let warning = decoded.warning { result["warning"] = .string(warning) }
    }
    return try jsonResult(.object(result))
  }
}

func handleCaptureInput(
  arguments: [String: Value],
  service: any HIDProviding
) async throws -> CallTool.Result {
  var args = ArgumentReader(arguments)
  let deviceID: UInt64
  let options: CaptureOptions
  let includeRaw: Bool
  let changesOnly: Bool
  do {
    deviceID = try args.deviceID()
    options = CaptureOptions(
      waitForFirstMs: try args.int("wait_for_first_ms", range: 0...CaptureLimits.maxWaitForFirstMs)
        ?? CaptureLimits.defaultWaitForFirstMs,
      durationMs: try args.int("duration_ms", range: 1...CaptureLimits.maxDurationMs)
        ?? CaptureLimits.defaultDurationMs,
      maxPackets: try args.int("max_packets", range: 1...CaptureLimits.maxMaxPackets)
        ?? CaptureLimits.defaultMaxPackets
    )
    includeRaw = try args.bool("include_raw") ?? false
    changesOnly = try args.bool("changes_only") ?? false
    try args.finish()
  } catch { return .error("\(error)") }

  return try await withHIDErrors {
    let parsed = try? ReportDescriptorParser.parse(await service.reportDescriptor(id: deviceID))
    let capture = try await service.captureInput(id: deviceID, options: options)
    return try jsonResult(
      summarizeCapture(
        capture,
        descriptor: parsed,
        includeRaw: includeRaw || parsed == nil,
        changesOnly: changesOnly
      )
    )
  }
}

func handleWriteReport(
  arguments: [String: Value],
  type: ReportType,
  service: any HIDProviding
) async throws -> CallTool.Result {
  var args = ArgumentReader(arguments)
  let deviceID: UInt64
  let reportID: UInt8
  let payload: [UInt8]
  do {
    deviceID = try args.deviceID()
    reportID = try args.reportID()
    guard let hex = try args.string("data_hex"), let bytes = HexFormat.parse(hex), !bytes.isEmpty
    else {
      throw HIDError.invalidArgument(
        "'data_hex' must be a non-empty string of hex bytes, e.g. \"01 ff\"."
      )
    }
    payload = bytes
    try args.finish()
  } catch { return .error("\(error)") }

  return try await withHIDErrors {
    // Report ID を使うデバイスでは先頭バイトに Report ID を付けて送る（IOHIDDeviceSetReport の約束）。
    let bytes = reportID == 0 ? payload : [reportID] + payload
    try await service.setReport(id: deviceID, type: type, reportID: reportID, bytes: bytes)
    return try jsonResult([
      "sent_hex": .string(HexFormat.format(bytes)), "length": .int(bytes.count),
    ])
  }
}

// MARK: - Arguments

/// 引数を読み、未知の引数があればエラーにする。
struct ArgumentReader {
  private var remaining: [String: Value]

  init(_ arguments: [String: Value]) { remaining = arguments }

  mutating func int(_ name: String, range: ClosedRange<Int>) throws -> Int? {
    switch remaining.removeValue(forKey: name) {
    case nil, .null: return nil
    case .int(let value) where range.contains(value): return value
    default:
      throw HIDError.invalidArgument(
        "'\(name)' must be an integer in \(range.lowerBound)...\(range.upperBound)."
      )
    }
  }

  mutating func bool(_ name: String) throws -> Bool? {
    switch remaining.removeValue(forKey: name) {
    case nil, .null: return nil
    case .bool(let value): return value
    default: throw HIDError.invalidArgument("'\(name)' must be a boolean.")
    }
  }

  mutating func string(_ name: String) throws -> String? {
    switch remaining.removeValue(forKey: name) {
    case nil, .null: return nil
    case .string(let value): return value
    default: throw HIDError.invalidArgument("'\(name)' must be a string.")
    }
  }

  mutating func deviceID() throws -> UInt64 {
    guard let value = try int("device_id", range: 0...Int.max) else {
      throw HIDError.invalidArgument("'device_id' is required. Get one from list_devices.")
    }
    return UInt64(value)
  }

  mutating func reportID() throws -> UInt8 {
    guard let value = try int("report_id", range: 0...255) else {
      throw HIDError.invalidArgument("'report_id' is required.")
    }
    return UInt8(value)
  }

  func finish() throws {
    guard remaining.isEmpty else {
      let names = remaining.keys.sorted().map { "'\($0)'" }.joined(separator: ", ")
      throw HIDError.invalidArgument("Unsupported argument(s): \(names).")
    }
  }
}

/// HIDError はツールエラー（isError）として AI に返す。それ以外は SDK に任せる。
private func withHIDErrors(
  _ body: () async throws -> CallTool.Result
) async throws -> CallTool.Result {
  do { return try await body() } catch let error as HIDError { return .error(error.description) }
}

// 新旧の MCP クライアント向けに、構造化 JSON とテキストの両方を返す。
private func jsonResult(_ value: Value) throws -> CallTool.Result {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  let data = try encoder.encode(value)
  return CallTool.Result(
    content: [.text(String(decoding: data, as: UTF8.self))],
    structuredContent: value
  )
}
