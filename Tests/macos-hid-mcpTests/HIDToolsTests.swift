import Foundation
import HIDDescriptor
import HIDFormat
import MCP
import Testing

@testable import macos_hid_mcp

private actor MockHIDService: HIDProviding {
  struct ReportCall: Equatable {
    let type: ReportType
    let reportID: UInt8
    let bytes: [UInt8]
  }

  let devices: [HIDDeviceInfo]
  let descriptor: [UInt8]
  var capture = CaptureResult(started: false, packets: [], rawPacketCount: 0, truncated: false)
  var featureReport: [UInt8] = [0x03, 0x10, 0x20]
  private(set) var lastCaptureOptions: CaptureOptions?
  private(set) var lastSetReport: ReportCall?
  private(set) var lastGetLength: Int?

  init(devices: [HIDDeviceInfo], descriptor: [UInt8]) {
    self.devices = devices
    self.descriptor = descriptor
  }

  func setCapture(_ result: CaptureResult) { capture = result }

  func listDevices(filter: DeviceFilter) async -> [HIDDeviceInfo] { devices.filter(filter.matches) }

  func deviceInfo(id: UInt64) async throws -> HIDDeviceInfo {
    guard let device = devices.first(where: { $0.deviceID == id }) else {
      throw HIDError.deviceNotFound(id)
    }
    return device
  }

  func reportDescriptor(id: UInt64) async throws -> [UInt8] {
    _ = try await deviceInfo(id: id)
    return descriptor
  }

  func getReport(id: UInt64, type: ReportType, reportID: UInt8, length: Int) async throws -> [UInt8]
  {
    try checkAllowed(id)
    lastGetLength = length
    return featureReport
  }

  func setReport(id: UInt64, type: ReportType, reportID: UInt8, bytes: [UInt8]) async throws {
    try checkAllowed(id)
    lastSetReport = ReportCall(type: type, reportID: reportID, bytes: bytes)
  }

  func captureInput(id: UInt64, options: CaptureOptions) async throws -> CaptureResult {
    try checkAllowed(id)
    lastCaptureOptions = options
    return capture
  }

  private func checkAllowed(_ id: UInt64) throws {
    guard let device = devices.first(where: { $0.deviceID == id }) else {
      throw HIDError.deviceNotFound(id)
    }
    if let reason = device.blockedReason { throw HIDError.blocked(id, reason) }
  }
}

private func device(id: UInt64, vendor: Int, product: Int, usages: [UsagePair]) -> HIDDeviceInfo {
  HIDDeviceInfo(
    deviceID: id,
    vendorID: vendor,
    productID: product,
    product: "Device \(id)",
    manufacturer: nil,
    serialNumber: nil,
    transport: "Bluetooth",
    primaryUsage: usages.first,
    usages: usages,
    maxInputReportSize: 3,
    maxOutputReportSize: nil,
    maxFeatureReportSize: 8,
    blockedReason: blockedReason(for: usages)
  )
}

private let dial = device(
  id: 100,
  vendor: 0x045E,
  product: 0x091B,
  usages: [UsagePair(usagePage: 0x01, usage: 0x0E)]
)
private let keyboard = device(
  id: 200,
  vendor: 0x05AC,
  product: 0x0250,
  usages: [UsagePair(usagePage: 0x01, usage: 0x06), UsagePair(usagePage: 0x0C, usage: 0x01)]
)

private func makeService(descriptor: [UInt8] = SampleDescriptors.radialController) -> MockHIDService
{ MockHIDService(devices: [dial, keyboard], descriptor: descriptor) }

private func object(_ result: CallTool.Result) -> [String: Value]? {
  result.structuredContent?.objectValue
}

@Suite("HIDTools") struct HIDToolsTests {
  @Test("list_devices filters by IDs and usages and marks keyboards as blocked") func listDevices()
    async throws
  {
    let service = makeService()

    let all = try await handleListDevices(arguments: [:], service: service)
    let devices = try #require(object(all)?["devices"]?.arrayValue)
    #expect(devices.count == 2)
    #expect(devices[1].objectValue?["blocked_reason"]?.stringValue != nil)
    #expect(devices[0].objectValue?["blocked_reason"] == nil)

    let filtered = try await handleListDevices(
      arguments: ["vendor_id": .int(0x045E), "usage_page": .int(1), "usage": .int(0x0E)],
      service: service
    )
    #expect(object(filtered)?["devices"]?.arrayValue?.count == 1)

    for bad: [String: Value] in [["vendor_id": .int(-1)], ["usage": .string("1")], ["x": .int(1)]] {
      #expect(try await handleListDevices(arguments: bad, service: service).isError == true)
    }
  }

  @Test("get_descriptor returns raw hex and the parsed report table") func getDescriptor()
    async throws
  {
    let service = makeService()
    let result = try await handleGetDescriptor(
      arguments: ["device_id": .int(100)],
      service: service
    )
    let content = try #require(object(result))
    #expect(content["raw_hex"]?.stringValue?.hasPrefix("05 01 09 0e") == true)
    #expect(content["has_report_ids"] == .bool(true))
    let report = try #require(content["reports"]?.arrayValue?.first?.objectValue)
    #expect(report["type"] == .string("input"))
    #expect(report["byte_length"] == .int(3))

    let noRaw = try await handleGetDescriptor(
      arguments: ["device_id": .int(100), "include_raw": .bool(false)],
      service: service
    )
    #expect(object(noRaw)?["raw_hex"] == nil)

    let missing = try await handleGetDescriptor(arguments: ["device_id": .int(1)], service: service)
    #expect(missing.isError == true)
    #expect(try await handleGetDescriptor(arguments: [:], service: service).isError == true)
  }

  @Test("read_feature_report sizes the buffer from the descriptor and decodes values")
  func readFeatureReport() async throws {
    let service = makeService(descriptor: SampleDescriptors.consumerWithFeature)
    let result = try await handleReadFeatureReport(
      arguments: ["device_id": .int(100), "report_id": .int(3)],
      service: service
    )
    #expect(result.isError != true)
    #expect(await service.lastGetLength == 3)
    let values = try #require(object(result)?["values"]?.objectValue)
    #expect(values["Consumer:Consumer Control > Vendor 0xFF00:0x0001"] == .int(0x10))
    #expect(values["Consumer:Consumer Control > Vendor 0xFF00:0x0001#2"] == .int(0x20))

    let blocked = try await handleReadFeatureReport(
      arguments: ["device_id": .int(200), "report_id": .int(0)],
      service: service
    )
    #expect(blocked.isError == true)

    let badID = try await handleReadFeatureReport(
      arguments: ["device_id": .int(100), "report_id": .int(256)],
      service: service
    )
    #expect(badID.isError == true)
  }

  @Test("capture_input applies defaults, decodes packets and supports changes_only")
  func captureInput() async throws {
    let service = makeService()
    await service.setCapture(
      CaptureResult(
        started: true,
        packets: [
          CapturedPacket(timeMs: 0, bytes: [0x01, 0x04, 0x00], repeatCount: 3),
          CapturedPacket(timeMs: 40, bytes: [0x01, 0x01, 0x00], repeatCount: 1),
        ],
        rawPacketCount: 4,
        truncated: false
      )
    )

    let result = try await handleCaptureInput(arguments: ["device_id": .int(100)], service: service)
    #expect(
      await service.lastCaptureOptions
        == CaptureOptions(
          waitForFirstMs: CaptureLimits.defaultWaitForFirstMs,
          durationMs: CaptureLimits.defaultDurationMs,
          maxPackets: CaptureLimits.defaultMaxPackets
        )
    )
    let packets = try #require(object(result)?["packets"]?.arrayValue)
    let first = try #require(packets[0].objectValue)
    #expect(first["repeat"] == .int(3))
    #expect(first["hex"] == nil)
    #expect(first["values"]?.objectValue?["Generic Desktop:Dial"] == .int(2))

    let changes = try await handleCaptureInput(
      arguments: ["device_id": .int(100), "changes_only": .bool(true), "include_raw": .bool(true)],
      service: service
    )
    let changed = try #require(object(changes)?["packets"]?.arrayValue)
    #expect(changed[0].objectValue?["hex"] == .string("01 04 00"))
    // 2 件目は Button が 0→1 に変わり、Dial は相対値 0 なので省かれる。
    #expect(changed[1].objectValue?["values"] == .object(["Button:1": .int(1)]))

    let tooLong = try await handleCaptureInput(
      arguments: ["device_id": .int(100), "duration_ms": .int(CaptureLimits.maxDurationMs + 1)],
      service: service
    )
    #expect(tooLong.isError == true)

    let blocked = try await handleCaptureInput(
      arguments: ["device_id": .int(200)],
      service: service
    )
    #expect(blocked.isError == true)
    #expect(blocked.content.description.contains("keylogger"))
  }

  @Test("capture_input explains when no report arrived") func captureTimeout() async throws {
    let service = makeService()
    let result = try await handleCaptureInput(arguments: ["device_id": .int(100)], service: service)
    #expect(object(result)?["started"] == .bool(false))
    #expect(object(result)?["note"]?.stringValue?.contains("Input Monitoring") == true)
  }

  @Test("write reports prepend the report ID and validate hex") func writeReport() async throws {
    let service = makeService()
    let result = try await handleWriteReport(
      arguments: ["device_id": .int(100), "report_id": .int(5), "data_hex": .string("0x01, ff")],
      type: .feature,
      service: service
    )
    #expect(result.isError != true)
    #expect(
      await service.lastSetReport
        == MockHIDService.ReportCall(type: .feature, reportID: 5, bytes: [0x05, 0x01, 0xFF])
    )

    _ = try await handleWriteReport(
      arguments: ["device_id": .int(100), "report_id": .int(0), "data_hex": .string("0102")],
      type: .output,
      service: service
    )
    #expect(await service.lastSetReport?.bytes == [0x01, 0x02])

    for hex in ["0", "zz", ""] {
      let bad = try await handleWriteReport(
        arguments: ["device_id": .int(100), "report_id": .int(0), "data_hex": .string(hex)],
        type: .output,
        service: service
      )
      #expect(bad.isError == true)
    }
  }

  @Test("write tools are registered only with --allow-write") func configuration() {
    #expect(ToolConfiguration.parse([]).allowWrite == false)
    #expect(ToolConfiguration.parse(["--allow-write"]).allowWrite == true)
  }

  @Test("duplicate usage names are qualified by collection") func keyedValueNames() {
    let keys = keyedValues([
      DecodedValue(usage: "Ordinal:3", value: 15, collection: "Haptics:Duration List"),
      DecodedValue(usage: "Ordinal:3", value: 4, collection: "Haptics:Waveform List"),
      DecodedValue(usage: "Button:1", value: 0, collection: "Digitizer:Puck"),
    ]).map(\.key)
    #expect(
      keys == [
        "Haptics:Duration List > Ordinal:3", "Haptics:Waveform List > Ordinal:3", "Button:1",
      ]
    )
  }

  @Test("hex formatting round-trips") func hex() {
    #expect(HexFormat.format([0x00, 0x0A, 0xFF]) == "00 0a ff")
    #expect(HexFormat.parse("00 0A ff") == [0x00, 0x0A, 0xFF])
    #expect(HexFormat.parse("0x01,0x02") == [0x01, 0x02])
    #expect(HexFormat.parse("abc") == nil)
  }
}
