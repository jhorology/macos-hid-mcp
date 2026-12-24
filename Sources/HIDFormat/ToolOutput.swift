import Foundation
import HIDDescriptor
import MCP

// MCP ツールの出力（JSON）を組み立てる。評価ツール（descriptor-eval）も同じ形式を使うため、
// サーバー本体から分けている。

/// 受信した Input Report 1 件（連続する同一内容はまとめる）。
public struct CapturedPacket: Sendable, Equatable {
  /// 最初のパケットからの経過ミリ秒。
  public let timeMs: Int
  public let bytes: [UInt8]
  public var repeatCount: Int

  public init(timeMs: Int, bytes: [UInt8], repeatCount: Int) {
    self.timeMs = timeMs
    self.bytes = bytes
    self.repeatCount = repeatCount
  }
}

public struct CaptureResult: Sendable, Equatable {
  public let started: Bool
  public let packets: [CapturedPacket]
  /// まとめる前のパケット数。
  public let rawPacketCount: Int
  public let truncated: Bool

  public init(started: Bool, packets: [CapturedPacket], rawPacketCount: Int, truncated: Bool) {
    self.started = started
    self.packets = packets
    self.rawPacketCount = rawPacketCount
    self.truncated = truncated
  }
}

/// get_descriptor の結果（device_id を除く）。
public func descriptorSummary(_ bytes: [UInt8], includeRaw: Bool) -> [String: Value] {
  var result: [String: Value] = ["length": .int(bytes.count)]
  if includeRaw { result["raw_hex"] = .string(HexFormat.format(bytes)) }
  do {
    let parsed = try ReportDescriptorParser.parse(bytes)
    result["has_report_ids"] = .bool(parsed.hasReportIDs)
    result["application_usages"] = .array(parsed.applicationUsages.map { .string($0.name) })
    result["reports"] = .array(
      parsed.reports.map { describe($0, hasReportIDs: parsed.hasReportIDs) }
    )
  } catch { result["parse_error"] = .string("\(error)") }
  return result
}

public func summarizeCapture(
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
public func valuesObject(_ values: [DecodedValue]) -> Value {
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
public func keyedValues(_ values: [DecodedValue]) -> [(key: String, value: DecodedValue)] {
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

public enum HexFormat {
  public static func format(_ bytes: [UInt8]) -> String {
    bytes.map { byte in
      let digits = String(byte, radix: 16)
      return digits.count == 1 ? "0" + digits : digits
    }.joined(separator: " ")
  }

  /// "01 ff", "01ff", "0x01,0xff" などを受け付ける。
  public static func parse(_ text: String) -> [UInt8]? {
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
