import Foundation
import HIDDescriptor
import HIDFormat
import IOKit
import IOKit.hid
import Synchronization

// IOKit のエラーコードのうち、マクロのため Swift から見えないもの。
private let ioReturnNotPermitted = IOReturn(bitPattern: 0xE000_02E2)
private let ioReturnNotPrivileged = IOReturn(bitPattern: 0xE000_02C1)

/// IOHIDManager / IOHIDDevice を使う実装。
///
/// デバイスは操作のたびに Registry Entry ID から IOHIDDevice を作り直す。
/// dispatch queue に一度 Activate したデバイスは Cancel 後に再利用できないため。
actor HIDService: HIDProviding {
  func listDevices(filter: DeviceFilter) async -> [HIDDeviceInfo] {
    // Manager はランループに載せないと接続・切断の通知を受けず、
    // SetDeviceMatching 時点の一覧を返し続けるので、呼び出しごとに作り直す。
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    // IOHIDManagerOpen はキーボードも開いて入力監視の許可を求めてしまうので呼ばない。
    // 列挙だけなら Open しなくても CopyDevices できる。
    IOHIDManagerSetDeviceMatching(manager, nil)
    guard let set = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }
    return set.compactMap(Self.info(of:)).filter(filter.matches).sorted {
      ($0.vendorID ?? 0, $0.productID ?? 0, $0.deviceID) < (
        $1.vendorID ?? 0, $1.productID ?? 0, $1.deviceID
      )
    }
  }

  func deviceInfo(id: UInt64) async throws -> HIDDeviceInfo {
    let device = try Self.makeDevice(id: id)
    guard let info = Self.info(of: device) else { throw HIDError.deviceNotFound(id) }
    return info
  }

  func reportDescriptor(id: UInt64) async throws -> [UInt8] {
    let device = try Self.makeDevice(id: id)
    guard let data = Self.property(device, kIOHIDReportDescriptorKey) as? Data else {
      throw HIDError.descriptorUnavailable(id)
    }
    return [UInt8](data)
  }

  func getReport(id: UInt64, type: ReportType, reportID: UInt8, length: Int) async throws -> [UInt8]
  {
    let device = try Self.openUnblocked(id: id)
    defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }

    var buffer = [UInt8](repeating: 0, count: max(length, 1))
    // Report ID を使うデバイスでは、先頭バイトに Report ID を入れて渡し、先頭バイトに Report ID が入って返る。
    buffer[0] = reportID
    var actualLength = CFIndex(buffer.count)
    let result = IOHIDDeviceGetReport(
      device,
      type.ioKitType,
      CFIndex(reportID),
      &buffer,
      &actualLength
    )
    try Self.check(result, "IOHIDDeviceGetReport")
    return Array(buffer.prefix(actualLength))
  }

  func setReport(id: UInt64, type: ReportType, reportID: UInt8, bytes: [UInt8]) async throws {
    let device = try Self.openUnblocked(id: id)
    defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
    let result = IOHIDDeviceSetReport(device, type.ioKitType, CFIndex(reportID), bytes, bytes.count)
    try Self.check(result, "IOHIDDeviceSetReport")
  }

  func captureInput(id: UInt64, options: CaptureOptions) async throws -> CaptureResult {
    let device = try Self.openUnblocked(id: id)
    let info = Self.info(of: device)
    let bufferSize = max(info?.maxInputReportSize ?? 64, 1)

    let collector = InputCollector(maxPackets: options.maxPackets)
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    let context = Unmanaged.passRetained(collector).toOpaque()
    let queue = DispatchQueue(label: "macos-hid-mcp.capture.\(id)")

    let cancelled = AsyncStream<Void>.makeStream()
    IOHIDDeviceSetDispatchQueue(device, queue)
    IOHIDDeviceSetCancelHandler(device) {
      IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
      buffer.deallocate()
      Unmanaged<InputCollector>.fromOpaque(context).release()
      cancelled.continuation.finish()
    }
    IOHIDDeviceRegisterInputReportCallback(
      device,
      buffer,
      CFIndex(bufferSize),
      { context, _, _, _, _, report, length in
        guard let context else { return }
        let collector = Unmanaged<InputCollector>.fromOpaque(context).takeUnretainedValue()
        collector.receive(Array(UnsafeBufferPointer(start: report, count: length)))
      },
      context
    )
    IOHIDDeviceActivate(device)

    let clock = ContinuousClock()
    let start = clock.now
    while true {
      try? await Task.sleep(for: .milliseconds(10))
      let now = clock.now
      let snapshot = collector.snapshot()
      if Task.isCancelled { break }
      if let first = snapshot.firstAt {
        if now - first >= .milliseconds(options.durationMs) || snapshot.isFull { break }
      } else if now - start >= .milliseconds(options.waitForFirstMs) {
        break
      }
    }

    IOHIDDeviceCancel(device)
    for await _ in cancelled.stream {}
    return collector.result()
  }

  // MARK: - IOKit helpers

  private static func makeDevice(id: UInt64) throws -> IOHIDDevice {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
    guard service != IO_OBJECT_NULL else { throw HIDError.deviceNotFound(id) }
    defer { IOObjectRelease(service) }
    guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
      throw HIDError.deviceNotFound(id)
    }
    return device
  }

  private static func openUnblocked(id: UInt64) throws -> IOHIDDevice {
    let device = try makeDevice(id: id)
    if let info = info(of: device), let reason = info.blockedReason {
      throw HIDError.blocked(id, reason)
    }
    try check(IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)), "IOHIDDeviceOpen")
    return device
  }

  private static func check(_ result: IOReturn, _ operation: String) throws {
    switch result {
    case kIOReturnSuccess: return
    case ioReturnNotPermitted, ioReturnNotPrivileged: throw HIDError.notPermitted
    default: throw HIDError.ioKit(operation, result)
    }
  }

  private static func property(_ device: IOHIDDevice, _ key: String) -> Any? {
    IOHIDDeviceGetProperty(device, key as CFString)
  }

  private static func intProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
    (property(device, key) as? NSNumber)?.intValue
  }

  private static func info(of device: IOHIDDevice) -> HIDDeviceInfo? {
    let service = IOHIDDeviceGetService(device)
    var entryID: UInt64 = 0
    guard service != IO_OBJECT_NULL,
      IORegistryEntryGetRegistryEntryID(service, &entryID) == kIOReturnSuccess
    else { return nil }

    var usages: [UsagePair] = []
    if let pairs = property(device, kIOHIDDeviceUsagePairsKey) as? [[String: Any]] {
      for pair in pairs {
        guard let page = (pair[kIOHIDDeviceUsagePageKey] as? NSNumber)?.uint16Value,
          let usage = (pair[kIOHIDDeviceUsageKey] as? NSNumber)?.uint16Value
        else { continue }
        usages.append(UsagePair(usagePage: page, usage: usage))
      }
    }
    var primary: UsagePair?
    if let page = intProperty(device, kIOHIDPrimaryUsagePageKey),
      let usage = intProperty(device, kIOHIDPrimaryUsageKey)
    {
      primary = UsagePair(
        usagePage: UInt16(truncatingIfNeeded: page),
        usage: UInt16(truncatingIfNeeded: usage)
      )
      if let primary, !usages.contains(primary) { usages.insert(primary, at: 0) }
    }

    return HIDDeviceInfo(
      deviceID: entryID,
      vendorID: intProperty(device, kIOHIDVendorIDKey),
      productID: intProperty(device, kIOHIDProductIDKey),
      product: property(device, kIOHIDProductKey) as? String,
      manufacturer: property(device, kIOHIDManufacturerKey) as? String,
      serialNumber: property(device, kIOHIDSerialNumberKey) as? String,
      transport: property(device, kIOHIDTransportKey) as? String,
      primaryUsage: primary,
      usages: usages,
      maxInputReportSize: intProperty(device, kIOHIDMaxInputReportSizeKey),
      maxOutputReportSize: intProperty(device, kIOHIDMaxOutputReportSizeKey),
      maxFeatureReportSize: intProperty(device, kIOHIDMaxFeatureReportSizeKey),
      blockedReason: blockedReason(for: usages)
    )
  }
}

extension ReportType {
  fileprivate var ioKitType: IOHIDReportType {
    switch self {
    case .input: kIOHIDReportTypeInput
    case .output: kIOHIDReportTypeOutput
    case .feature: kIOHIDReportTypeFeature
    }
  }
}

/// IOKit のコールバック（dispatch queue 上）から受け取ったパケットを溜める。
final class InputCollector: Sendable {
  struct Snapshot {
    let firstAt: ContinuousClock.Instant?
    let isFull: Bool
  }

  private struct State {
    var firstAt: ContinuousClock.Instant?
    var packets: [CapturedPacket] = []
    var rawCount = 0
    var truncated = false
  }

  private let maxPackets: Int
  private let state = Mutex(State())

  init(maxPackets: Int) { self.maxPackets = maxPackets }

  func receive(_ bytes: [UInt8], at now: ContinuousClock.Instant = .now) {
    state.withLock { state in
      let first = state.firstAt ?? now
      state.firstAt = first
      state.rawCount += 1
      // 同じ内容が続く場合（押しっぱなしのボタン等）は 1 件にまとめる。
      if let last = state.packets.indices.last, state.packets[last].bytes == bytes {
        state.packets[last].repeatCount += 1
        return
      }
      guard state.packets.count < maxPackets else {
        state.truncated = true
        return
      }
      let elapsed = now - first
      let ms = Int(
        elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
      )
      state.packets.append(CapturedPacket(timeMs: ms, bytes: bytes, repeatCount: 1))
    }
  }

  func snapshot() -> Snapshot {
    state.withLock { Snapshot(firstAt: $0.firstAt, isFull: $0.packets.count >= maxPackets) }
  }

  func result() -> CaptureResult {
    state.withLock { state in
      CaptureResult(
        started: state.firstAt != nil,
        packets: state.packets,
        rawPacketCount: state.rawCount,
        // max_packets に達して打ち切った場合も、その後のパケットを取りこぼした可能性がある。
        truncated: state.truncated || state.packets.count >= maxPackets
      )
    }
  }
}
