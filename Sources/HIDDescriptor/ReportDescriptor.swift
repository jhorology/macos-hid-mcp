// HID Report Descriptor のパーサー。
// 仕様: Device Class Definition for HID 1.11, 6.2.2 Report Descriptor.

public enum ReportType: String, Codable, Sendable, CaseIterable {
  case input
  case output
  case feature
}

/// Usage Page と Usage の組。
public struct Usage: Hashable, Codable, Sendable {
  public let page: UInt16
  public let id: UInt16

  public init(page: UInt16, id: UInt16) {
    self.page = page
    self.id = id
  }

  /// 拡張 Usage（4 バイト）を分解する。
  init(extended value: UInt32) { self.init(page: UInt16(value >> 16), id: UInt16(value & 0xFFFF)) }

  public var name: String { UsageNames.name(of: self) }
}

/// Main item（Input / Output / Feature）1 つ分のフィールド。
public struct ReportField: Codable, Sendable, Equatable {
  public let reportType: ReportType
  public let reportID: UInt8
  /// Report ID バイトを除いたレポート先頭からのビット位置。
  public let bitOffset: Int
  public let reportSize: Int
  public let reportCount: Int
  public let logicalMinimum: Int32
  public let logicalMaximum: Int32
  public let physicalMinimum: Int32?
  public let physicalMaximum: Int32?
  public let unit: UInt32?
  public let unitExponent: Int32?
  public let flags: UInt32
  /// Variable ならば要素ごとの Usage、Array ならば選択肢となる Usage の一覧。
  public let usages: [Usage]
  /// 外側から内側への Collection の Usage。
  public let collectionPath: [Usage]

  /// Usage を持たない Collection を除いた collectionPath。
  public var namedCollections: [Usage] { collectionPath.filter { $0 != Usage(page: 0, id: 0) } }

  public var isConstant: Bool { flags & 0x01 != 0 }
  public var isVariable: Bool { flags & 0x02 != 0 }
  public var isRelative: Bool { flags & 0x04 != 0 }
  public var isSigned: Bool { logicalMinimum < 0 }
  public var bitLength: Int { reportSize * reportCount }

  /// Variable フィールドの i 番目の要素の Usage。Usage が足りない場合は最後の Usage を繰り返す（仕様どおり）。
  public func usage(at index: Int) -> Usage? {
    guard !usages.isEmpty else { return nil }
    return usages[min(index, usages.count - 1)]
  }
}

/// 同じ種類・同じ Report ID のフィールドをまとめたもの。
public struct ReportLayout: Codable, Sendable, Equatable {
  public let reportType: ReportType
  public let reportID: UInt8
  /// Report ID バイトを除いたビット長。
  public let bitLength: Int
  public let fields: [ReportField]

  /// Report ID バイトを含むバイト長。
  public func byteLength(hasReportIDs: Bool) -> Int { (bitLength + 7) / 8 + (hasReportIDs ? 1 : 0) }
}

public struct ParsedDescriptor: Codable, Sendable, Equatable {
  public let fields: [ReportField]
  /// Report ID を 1 つでも使っていれば true。その場合、レポートの先頭 1 バイトは Report ID。
  public let hasReportIDs: Bool
  /// 最上位の Application Collection の Usage。
  public let applicationUsages: [Usage]

  public var reports: [ReportLayout] {
    var order: [ReportKey] = []
    var grouped: [ReportKey: [ReportField]] = [:]
    for field in fields {
      let key = ReportKey(type: field.reportType, id: field.reportID)
      if grouped[key] == nil { order.append(key) }
      grouped[key, default: []].append(field)
    }
    return order.map { key in
      let fields = grouped[key] ?? []
      let length = fields.map { $0.bitOffset + $0.bitLength }.max() ?? 0
      return ReportLayout(reportType: key.type, reportID: key.id, bitLength: length, fields: fields)
    }
  }

  public func report(type: ReportType, id: UInt8) -> ReportLayout? {
    reports.first { $0.reportType == type && $0.reportID == id }
  }
}

struct ReportKey: Hashable {
  let type: ReportType
  let id: UInt8
}

public enum DescriptorParseError: Error, Equatable, CustomStringConvertible {
  case truncatedItem(offset: Int)
  case popWithoutPush(offset: Int)
  case unbalancedCollection(offset: Int)

  public var description: String {
    switch self {
    case .truncatedItem(let offset): "Descriptor item at byte \(offset) is truncated."
    case .popWithoutPush(let offset): "Pop without matching Push at byte \(offset)."
    case .unbalancedCollection(let offset): "End Collection without Collection at byte \(offset)."
    }
  }
}

public enum ReportDescriptorParser {
  private struct GlobalState {
    var usagePage: UInt16 = 0
    var logicalMinimum: Int32 = 0
    var logicalMaximum: Int32 = 0
    var logicalMaximumRaw: UInt32 = 0
    var logicalMaximumSize = 0
    var physicalMinimum: Int32?
    var physicalMaximum: Int32?
    var unitExponent: Int32?
    var unit: UInt32?
    var reportSize = 0
    var reportID: UInt8 = 0
    var reportCount = 0
  }

  private struct LocalState {
    var usages: [Usage] = []
    var usageMinimum: UInt32?
    var usageMinimumIsExtended = false
    var usageMaximum: UInt32?
    var usageMaximumIsExtended = false
  }

  public static func parse(_ bytes: [UInt8]) throws -> ParsedDescriptor {
    var global = GlobalState()
    var globalStack: [GlobalState] = []
    var local = LocalState()
    var collections: [Usage] = []
    var applicationUsages: [Usage] = []
    var fields: [ReportField] = []
    var bitOffsets: [ReportKey: Int] = [:]
    var hasReportIDs = false

    var index = 0
    while index < bytes.count {
      let itemStart = index
      let prefix = bytes[index]
      index += 1

      // Long item: 0xFE, size, tag, data...（実際にはほぼ使われないので読み飛ばす）
      if prefix == 0xFE {
        guard index < bytes.count else {
          throw DescriptorParseError.truncatedItem(offset: itemStart)
        }
        let size = Int(bytes[index])
        index += 2 + size
        guard index <= bytes.count else {
          throw DescriptorParseError.truncatedItem(offset: itemStart)
        }
        continue
      }

      let size = [0, 1, 2, 4][Int(prefix & 0x03)]
      let type = (prefix >> 2) & 0x03
      let tag = prefix >> 4
      guard index + size <= bytes.count else {
        throw DescriptorParseError.truncatedItem(offset: itemStart)
      }
      var raw: UInt32 = 0
      for i in 0..<size { raw |= UInt32(bytes[index + i]) << (8 * i) }
      index += size
      let signed = signExtend(raw, size: size)

      switch type {
      case 0:  // Main
        switch tag {
        case 0x8, 0x9, 0xB:  // Input, Output, Feature
          let reportType: ReportType = tag == 0x8 ? .input : tag == 0x9 ? .output : .feature
          let key = ReportKey(type: reportType, id: global.reportID)
          let offset = bitOffsets[key, default: 0]
          let isVariable = raw & 0x02 != 0
          let field = ReportField(
            reportType: reportType,
            reportID: global.reportID,
            bitOffset: offset,
            reportSize: global.reportSize,
            reportCount: global.reportCount,
            logicalMinimum: global.logicalMinimum,
            logicalMaximum: resolvedLogicalMaximum(global),
            physicalMinimum: global.physicalMinimum,
            physicalMaximum: global.physicalMaximum,
            unit: global.unit,
            unitExponent: global.unitExponent,
            flags: raw,
            usages: resolveUsages(
              local,
              global: global,
              count: isVariable ? global.reportCount : nil
            ),
            collectionPath: collections
          )
          fields.append(field)
          bitOffsets[key] = offset + field.bitLength
        case 0xA:  // Collection
          let usage = resolveUsages(local, global: global, count: 1).first ?? Usage(page: 0, id: 0)
          if raw == 0x01 && collections.isEmpty { applicationUsages.append(usage) }
          collections.append(usage)
        case 0xC:  // End Collection
          guard !collections.isEmpty else {
            throw DescriptorParseError.unbalancedCollection(offset: itemStart)
          }
          collections.removeLast()
        default: break
        }
        local = LocalState()

      case 1:  // Global
        switch tag {
        case 0x0: global.usagePage = UInt16(truncatingIfNeeded: raw)
        case 0x1: global.logicalMinimum = signed
        case 0x2:
          global.logicalMaximum = signed
          global.logicalMaximumRaw = raw
          global.logicalMaximumSize = size
        case 0x3: global.physicalMinimum = signed
        case 0x4: global.physicalMaximum = signed
        case 0x5: global.unitExponent = signed
        case 0x6: global.unit = raw
        case 0x7: global.reportSize = Int(raw)
        case 0x8:
          global.reportID = UInt8(truncatingIfNeeded: raw)
          hasReportIDs = true
        case 0x9: global.reportCount = Int(raw)
        case 0xA: globalStack.append(global)
        case 0xB:
          guard let restored = globalStack.popLast() else {
            throw DescriptorParseError.popWithoutPush(offset: itemStart)
          }
          global = restored
        default: break
        }

      case 2:  // Local
        switch tag {
        case 0x0:
          local.usages.append(
            size == 4
              ? Usage(extended: raw) : Usage(page: global.usagePage, id: UInt16(raw & 0xFFFF))
          )
        case 0x1:
          local.usageMinimum = raw
          local.usageMinimumIsExtended = size == 4
        case 0x2:
          local.usageMaximum = raw
          local.usageMaximumIsExtended = size == 4
        default: break  // Designator, String, Delimiter は未対応
        }

      default: break  // Reserved
      }
    }

    return ParsedDescriptor(
      fields: fields,
      hasReportIDs: hasReportIDs,
      applicationUsages: applicationUsages
    )
  }

  private static func signExtend(_ raw: UInt32, size: Int) -> Int32 {
    switch size {
    case 1: Int32(Int8(truncatingIfNeeded: raw))
    case 2: Int32(Int16(truncatingIfNeeded: raw))
    case 4: Int32(bitPattern: raw)
    default: 0
    }
  }

  // Logical Minimum が 0 以上なのに Logical Maximum が符号付きで負になる記述（例: 0x26 0xFF 0x00 を
  // 0x25 0xFF と書く）はよくある誤りなので、符号なしとして解釈し直す。
  private static func resolvedLogicalMaximum(_ global: GlobalState) -> Int32 {
    if global.logicalMaximum < global.logicalMinimum && global.logicalMinimum >= 0
      && global.logicalMaximumSize < 4
    {
      return Int32(global.logicalMaximumRaw)
    }
    return global.logicalMaximum
  }

  private static func resolveUsages(
    _ local: LocalState,
    global: GlobalState,
    count: Int?
  ) -> [Usage] {
    var usages = local.usages
    if let minimum = local.usageMinimum, let maximum = local.usageMaximum, minimum <= maximum {
      let page = local.usageMinimumIsExtended ? UInt16(minimum >> 16) : global.usagePage
      let low = minimum & 0xFFFF
      let high = local.usageMaximumIsExtended ? maximum & 0xFFFF : maximum
      // 異常な範囲で巨大な配列を作らないよう上限を設ける。
      let upper = min(high, low + 0xFFFF, 0xFFFF)
      if low <= upper { usages += (low...upper).map { Usage(page: page, id: UInt16($0)) } }
    }
    if let count, usages.count > count { usages = Array(usages.prefix(count)) }
    return usages
  }
}
