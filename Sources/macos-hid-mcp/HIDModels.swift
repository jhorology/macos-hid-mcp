import Foundation
import HIDDescriptor

struct UsagePair: Codable, Sendable, Equatable {
  let usagePage: UInt16
  let usage: UInt16
  let name: String

  init(usagePage: UInt16, usage: UInt16) {
    self.usagePage = usagePage
    self.usage = usage
    self.name = Usage(page: usagePage, id: usage).name
  }

  enum CodingKeys: String, CodingKey {
    case usagePage = "usage_page"
    case usage
    case name
  }
}

struct HIDDeviceInfo: Codable, Sendable, Equatable {
  /// IORegistry の Entry ID。接続中は一意で、再接続すると変わる。
  let deviceID: UInt64
  let vendorID: Int?
  let productID: Int?
  let product: String?
  let manufacturer: String?
  let serialNumber: String?
  let transport: String?
  let primaryUsage: UsagePair?
  let usages: [UsagePair]
  let maxInputReportSize: Int?
  let maxOutputReportSize: Int?
  let maxFeatureReportSize: Int?
  /// キーボード・キーパッドなど、このサーバーが読み書きを拒否するデバイスの理由。
  let blockedReason: String?

  enum CodingKeys: String, CodingKey {
    case deviceID = "device_id"
    case vendorID = "vendor_id"
    case productID = "product_id"
    case product, manufacturer
    case serialNumber = "serial_number"
    case transport
    case primaryUsage = "primary_usage"
    case usages
    case maxInputReportSize = "max_input_report_size"
    case maxOutputReportSize = "max_output_report_size"
    case maxFeatureReportSize = "max_feature_report_size"
    case blockedReason = "blocked_reason"
  }
}

struct DeviceFilter: Sendable, Equatable {
  var vendorID: Int?
  var productID: Int?
  var usagePage: Int?
  var usage: Int?

  func matches(_ device: HIDDeviceInfo) -> Bool {
    if let vendorID, device.vendorID != vendorID { return false }
    if let productID, device.productID != productID { return false }
    if usagePage != nil || usage != nil {
      return device.usages.contains { pair in
        (usagePage == nil || Int(pair.usagePage) == usagePage)
          && (usage == nil || Int(pair.usage) == usage)
      }
    }
    return true
  }
}

/// 受信した Input Report 1 件（連続する同一内容はまとめる）。
struct CapturedPacket: Sendable, Equatable {
  /// 最初のパケットからの経過ミリ秒。
  let timeMs: Int
  let bytes: [UInt8]
  var repeatCount: Int
}

struct CaptureOptions: Sendable, Equatable {
  var waitForFirstMs: Int
  var durationMs: Int
  var maxPackets: Int
}

struct CaptureResult: Sendable, Equatable {
  let started: Bool
  let packets: [CapturedPacket]
  /// まとめる前のパケット数。
  let rawPacketCount: Int
  let truncated: Bool
}

enum HIDError: Error, Equatable, CustomStringConvertible {
  case deviceNotFound(UInt64)
  case blocked(UInt64, String)
  case notPermitted
  case ioKit(String, Int32)
  case descriptorUnavailable(UInt64)
  case invalidArgument(String)

  var description: String {
    switch self {
    case .deviceNotFound(let id):
      "No HID device with device_id \(id). Call list_devices again: IDs change when a device reconnects."
    case .blocked(let id, let reason): "Device \(id) is blocked by this server: \(reason)"
    case .notPermitted:
      """
      macOS denied access to the device (kIOReturnNotPermitted). Grant Input Monitoring to the app \
      that launched this MCP server (for example Terminal, iTerm, or Claude) in System Settings > \
      Privacy & Security > Input Monitoring, then restart that app.
      """
    case .ioKit(let operation, let code):
      "\(operation) failed: \(String(cString: mach_error_string(code))) (IOReturn 0x\(String(UInt32(bitPattern: code), radix: 16)))."
    case .descriptorUnavailable(let id): "Device \(id) does not expose a report descriptor."
    case .invalidArgument(let message): message
    }
  }
}

protocol HIDProviding: Sendable {
  func listDevices(filter: DeviceFilter) async -> [HIDDeviceInfo]
  func deviceInfo(id: UInt64) async throws -> HIDDeviceInfo
  func reportDescriptor(id: UInt64) async throws -> [UInt8]
  func getReport(id: UInt64, type: ReportType, reportID: UInt8, length: Int) async throws -> [UInt8]
  func setReport(id: UInt64, type: ReportType, reportID: UInt8, bytes: [UInt8]) async throws
  func captureInput(id: UInt64, options: CaptureOptions) async throws -> CaptureResult
}

/// キーロガーにならないよう、キーボードとキーパッドは読み書きを拒否する。
func blockedReason(for usages: [UsagePair]) -> String? {
  let blocked: [(UInt16, UInt16, String)] = [
    (0x01, 0x06, "Generic Desktop / Keyboard"), (0x01, 0x07, "Generic Desktop / Keypad"),
  ]
  for (page, usage, name) in blocked
  where usages.contains(where: { $0.usagePage == page && $0.usage == usage }) {
    return "\(name) devices are not readable or writable, so the server cannot act as a keylogger."
  }
  return nil
}
