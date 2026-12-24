import HIDDescriptor

/// テスト用のレポートを作る。値は非定数フィールドごとの要素の配列（[[Int64]]）で表す。
enum ReportEncoder {
  /// 値を持つフィールド（定数でなく、デコーダーが扱える 1〜32 ビット）。
  static func valueFields(_ layout: ReportLayout) -> [ReportField] {
    layout.fields.filter { !$0.isConstant && $0.reportSize > 0 && $0.reportSize <= 32 }
  }

  static func random(
    _ layout: ReportLayout,
    hasReportIDs: Bool,
    rng: inout SplitMix64
  ) -> (bytes: [UInt8], values: [[Int64]]) {
    let values = randomElements(layout, rng: &rng)
    return (encode(values, layout: layout, hasReportIDs: hasReportIDs), values)
  }

  static func randomElements(_ layout: ReportLayout, rng: inout SplitMix64) -> [[Int64]] {
    valueFields(layout).map { field in
      (0..<field.reportCount).map { _ in randomValue(field, rng: &rng) }
    }
  }

  /// 1〜2 個の要素を変える。相対値のフィールドは毎回小さな値か 0 にする（ダイヤルの回転のように）。
  static func mutate(_ values: inout [[Int64]], layout: ReportLayout, rng: inout SplitMix64) {
    let fields = valueFields(layout)
    for (i, field) in fields.enumerated() where field.isRelative {
      for j in values[i].indices {
        let range = valueRange(field)
        let step = Int64(rng.next() % 7) - 3
        values[i][j] = min(max(step, range.lowerBound), range.upperBound)
      }
    }
    let changes = 1 + Int(rng.next() % 2)
    for _ in 0..<changes {
      guard !fields.isEmpty else { return }
      let i = Int(rng.next() % UInt64(fields.count))
      guard !values[i].isEmpty else { continue }
      let j = Int(rng.next() % UInt64(values[i].count))
      values[i][j] = randomValue(fields[i], rng: &rng)
    }
  }

  static func encode(_ values: [[Int64]], layout: ReportLayout, hasReportIDs: Bool) -> [UInt8] {
    var payload = [UInt8](repeating: 0, count: (layout.bitLength + 7) / 8)
    for (field, elements) in zip(valueFields(layout), values) {
      for (i, element) in elements.enumerated() {
        let offset = field.bitOffset + i * field.reportSize
        let bits = UInt64(bitPattern: element)
        for bit in 0..<field.reportSize where bits & (1 << UInt64(bit)) != 0 {
          let position = offset + bit
          payload[position / 8] |= 1 << UInt8(position % 8)
        }
      }
    }
    return hasReportIDs ? [layout.reportID] + payload : payload
  }

  /// 論理値の範囲と、ビット数で表せる範囲の共通部分。
  static func valueRange(_ field: ReportField) -> ClosedRange<Int64> {
    let bits = Int64(field.reportSize)
    let representable: ClosedRange<Int64> =
      field.isSigned ? -(1 << (bits - 1))...((1 << (bits - 1)) - 1) : 0...((1 << bits) - 1)
    let low = max(Int64(field.logicalMinimum), representable.lowerBound)
    let high = min(Int64(field.logicalMaximum), representable.upperBound)
    return low <= high ? low...high : representable
  }

  private static func randomValue(_ field: ReportField, rng: inout SplitMix64) -> Int64 {
    let range = valueRange(field)
    let width = UInt64(range.upperBound - range.lowerBound) + 1
    return range.lowerBound + Int64(rng.next() % width)
  }
}

/// シードから同じ乱数列を作る（実行ごとに同じ問題になるように）。
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
