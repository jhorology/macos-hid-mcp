import Foundation
import HIDDescriptor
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
    var result: [String: Value] = ["device_id": .int(Int(deviceID)), "length": .int(bytes.count)]
    if includeRaw { result["raw_hex"] = .string(HexFormat.format(bytes)) }
    do {
      let parsed = try ReportDescriptorParser.parse(bytes)
      result["has_report_ids"] = .bool(parsed.hasReportIDs)
      result["application_usages"] = .array(parsed.applicationUsages.map { .string($0.name) })
      result["reports"] = .array(
        parsed.reports.map { describe($0, hasReportIDs: parsed.hasReportIDs) }
      )
    } catch { result["parse_error"] = .string("\(error)") }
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

// MARK: - Formatting

func summarizeCapture(
  _ capture: CaptureResult,
  descriptor: ParsedDescriptor?,
  includeRaw: Bool,
  changesOnly: Bool
) -> Value {
  var previous: [UInt8: [String: Value]] = [:]
  let packets: [Value] = capture.packets.map { packet in
    var entry: [String: Value] = ["t_ms": .int(packet.timeMs)]
    if packet.repeatCount > 1 { entry["repeat"] = .int(packet.repeatCount) }
    if includeRaw { entry["hex"] = .string(HexFormat.format(packet.bytes)) }
    if let descriptor {
      let decoded = ReportDecoder.decode(packet.bytes, type: .input, descriptor: descriptor)
      entry["report_id"] = .int(Int(decoded.reportID))
      guard case .object(var values) = valuesObject(decoded.values) else { return .object(entry) }
      if changesOnly {
        let last = previous[decoded.reportID] ?? [:]
        previous[decoded.reportID] = values
        let relative = Set(
          keyedValues(decoded.values).filter { $0.value.relative == true }.map(\.key)
        )
        values = values.filter { key, value in
          relative.contains(key) ? value != .int(0) : last[key] != value
        }
      }
      entry["values"] = .object(values)
      if let warning = decoded.warning { entry["warning"] = .string(warning) }
    }
    return .object(entry)
  }

  var result: [String: Value] = [
    "started": .bool(capture.started), "packet_count": .int(capture.packets.count),
    "raw_packet_count": .int(capture.rawPacketCount), "truncated": .bool(capture.truncated),
    "packets": .array(packets),
  ]
  if !capture.started {
    result["note"] = .string(
      "No input report arrived. Check that the user operated the device, or that the app running this server has Input Monitoring permission."
    )
  }
  return .object(result)
}

/// 値を {"Generic Desktop:Dial": 3, "Button:1": 0} の形にする。同名は "#2" などを付けて区別する。
func valuesObject(_ values: [DecodedValue]) -> Value {
  var object: [String: Value] = [:]
  for (key, value) in keyedValues(values) {
    if let number = value.value {
      object[key] = .int(Int(number))
    } else {
      object[key] = .array((value.selected ?? []).map(Value.string))
    }
  }
  return .object(object)
}

/// 出力のキーを決める。同じ Usage 名が複数あれば Collection 名を前に付け、それでも重なれば "#2" などを付ける。
func keyedValues(_ values: [DecodedValue]) -> [(key: String, value: DecodedValue)] {
  var counts: [String: Int] = [:]
  for value in values { counts[value.usage, default: 0] += 1 }
  var used: Set<String> = []
  return values.map { value in
    var base = value.usage
    if counts[value.usage, default: 0] > 1, let collection = value.collection {
      base = "\(collection) > \(value.usage)"
    }
    var key = base
    var suffix = 2
    while used.contains(key) {
      key = "\(base)#\(suffix)"
      suffix += 1
    }
    used.insert(key)
    return (key, value)
  }
}

private func describe(_ layout: ReportLayout, hasReportIDs: Bool) -> Value {
  .object([
    "type": .string(layout.reportType.rawValue), "report_id": .int(Int(layout.reportID)),
    "byte_length": .int(layout.byteLength(hasReportIDs: hasReportIDs)),
    "fields": .array(
      layout.fields.map { field in
        var object: [String: Value] = [
          "bit_offset": .int(field.bitOffset), "report_size": .int(field.reportSize),
          "report_count": .int(field.reportCount), "flags": .string(flagsDescription(field)),
        ]
        if !field.isConstant {
          object["logical_min"] = .int(Int(field.logicalMinimum))
          object["logical_max"] = .int(Int(field.logicalMaximum))
          object["usages"] = usagesSummary(field.usages)
        }
        if let min = field.physicalMinimum, let max = field.physicalMaximum, min != max {
          object["physical_min"] = .int(Int(min))
          object["physical_max"] = .int(Int(max))
        }
        if let unit = field.unit, unit != 0 {
          object["unit"] = .string("0x" + String(unit, radix: 16))
          object["unit_exponent"] = .int(Int(field.unitExponent ?? 0))
        }
        if !field.namedCollections.isEmpty {
          object["collection"] = .string(
            field.namedCollections.map(\.name).joined(separator: " > ")
          )
        }
        return .object(object)
      }
    ),
  ])
}

private func flagsDescription(_ field: ReportField) -> String {
  [
    field.isConstant ? "Cnst" : "Data", field.isVariable ? "Var" : "Ary",
    field.isRelative ? "Rel" : "Abs",
  ].joined(separator: ",")
}

/// 長い Usage の範囲（キーボードの 0〜255 など）は先頭と末尾だけにする。
private func usagesSummary(_ usages: [Usage]) -> Value {
  guard usages.count > 16, let first = usages.first, let last = usages.last else {
    return .array(usages.map { .string($0.name) })
  }
  return .string("\(first.name) … \(last.name) (\(usages.count) usages)")
}

enum HexFormat {
  static func format(_ bytes: [UInt8]) -> String {
    bytes.map { byte in
      let digits = String(byte, radix: 16)
      return digits.count == 1 ? "0" + digits : digits
    }.joined(separator: " ")
  }

  /// "01 ff", "01ff", "0x01,0xff" などを受け付ける。
  static func parse(_ text: String) -> [UInt8]? {
    let cleaned = text.lowercased().replacingOccurrences(of: "0x", with: "").filter {
      !" ,:-_\n\t".contains($0)
    }
    guard cleaned.count.isMultiple(of: 2), cleaned.allSatisfy(\.isHexDigit) else { return nil }
    var bytes: [UInt8] = []
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
      let next = cleaned.index(index, offsetBy: 2)
      guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    return bytes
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
