// 受信したレポートのバイト列を、Descriptor のレイアウトに従ってフィールドの値に変換する。

public struct DecodedValue: Codable, Sendable, Equatable {
  /// 例: "Generic Desktop:Dial", "Button:3"
  public let usage: String
  /// Variable フィールドの値。
  public let value: Int64?
  /// Array フィールドで選択されている Usage の一覧。
  public let selected: [String]?
  public let relative: Bool?
  /// 最も内側の（Usage を持つ）Collection の名前。
  public let collection: String?

  public init(
    usage: String,
    value: Int64? = nil,
    selected: [String]? = nil,
    relative: Bool? = nil,
    collection: String? = nil
  ) {
    self.usage = usage
    self.value = value
    self.selected = selected
    self.relative = relative
    self.collection = collection
  }
}

public struct DecodedReport: Codable, Sendable, Equatable {
  public let reportType: ReportType
  public let reportID: UInt8
  public let values: [DecodedValue]
  /// レイアウトが見つからない、または長さが足りないなどの注意事項。
  public let warning: String?
}

public enum ReportDecoder {
  /// - Parameter bytes: Report ID を使う Descriptor では、先頭 1 バイトが Report ID のバイト列。
  public static func decode(
    _ bytes: [UInt8],
    type: ReportType,
    descriptor: ParsedDescriptor
  ) -> DecodedReport {
    let reportID: UInt8 = descriptor.hasReportIDs ? (bytes.first ?? 0) : 0
    let payload = descriptor.hasReportIDs ? Array(bytes.dropFirst()) : bytes
    guard let layout = descriptor.report(type: type, id: reportID) else {
      return DecodedReport(
        reportType: type,
        reportID: reportID,
        values: [],
        warning: "No \(type.rawValue) report with ID \(reportID) in the descriptor."
      )
    }

    var values: [DecodedValue] = []
    for field in layout.fields where !field.isConstant && field.reportSize > 0 {
      if field.isVariable {
        for i in 0..<field.reportCount {
          let bitOffset = field.bitOffset + i * field.reportSize
          guard
            let value = extract(
              payload,
              bitOffset: bitOffset,
              bitSize: field.reportSize,
              signed: field.isSigned
            )
          else { continue }
          let name = field.usage(at: i)?.name ?? "Unknown"
          values.append(
            DecodedValue(
              usage: name,
              value: value,
              relative: field.isRelative ? true : nil,
              collection: field.namedCollections.last?.name
            )
          )
        }
      } else {
        var selected: [String] = []
        for i in 0..<field.reportCount {
          let bitOffset = field.bitOffset + i * field.reportSize
          guard
            let index = extract(
              payload,
              bitOffset: bitOffset,
              bitSize: field.reportSize,
              signed: field.isSigned
            ), index >= Int64(field.logicalMinimum), index <= Int64(field.logicalMaximum)
          else { continue }
          let position = Int(index - Int64(field.logicalMinimum))
          // 選択肢の Usage が 0 番目から始まる配列（キーボード等）では 0 は「押されていない」を表す。
          if let usage = field.usages.indices.contains(position) ? field.usages[position] : nil,
            usage.id != 0
          {
            selected.append(usage.name)
          }
        }
        let collections = field.namedCollections
        let name = collections.last?.name ?? "Array"
        let parent = collections.dropLast().last?.name
        values.append(DecodedValue(usage: name, selected: selected, collection: parent))
      }
    }

    let expected = (layout.bitLength + 7) / 8
    let warning =
      payload.count < expected
      ? "Report is \(payload.count) bytes but the descriptor expects \(expected)." : nil
    return DecodedReport(reportType: type, reportID: reportID, values: values, warning: warning)
  }

  /// リトルエンディアンのビット列から値を取り出す。範囲外なら nil。
  public static func extract(_ bytes: [UInt8], bitOffset: Int, bitSize: Int, signed: Bool) -> Int64?
  {
    guard bitSize > 0, bitSize <= 32, bitOffset >= 0, bitOffset + bitSize <= bytes.count * 8 else {
      return nil
    }
    var value: UInt64 = 0
    for bit in 0..<bitSize {
      let position = bitOffset + bit
      if bytes[position / 8] & (1 << UInt8(position % 8)) != 0 { value |= 1 << UInt64(bit) }
    }
    if signed && bitSize < 64 && value & (1 << UInt64(bitSize - 1)) != 0 {
      return Int64(bitPattern: value | ~((1 << UInt64(bitSize)) - 1))
    }
    return Int64(value)
  }
}
