import Foundation
import HIDDescriptor
import HIDFormat
import MCP

/// 評価する用途。それぞれ macos-hid-mcp の使い方に対応する。
enum EvalTask: String, CaseIterable, Sendable {
  /// MCP なしで Report Descriptor の hex を貼り、モデル自身にパースさせる使い方。
  case layout
  /// get_descriptor の表をもとに、レポートのバイト列を手で読む使い方（ライブラリ実装の検証など）。
  case decode
  /// capture_input の結果を読み取って答える使い方（MCP 経由の普段の使い方）。
  case interpret

  var summary: String {
    switch self {
    case .layout: "raw descriptor hex → field layout (model parses the descriptor itself)"
    case .decode: "get_descriptor table + report bytes → element values"
    case .interpret: "capture_input result → answers to questions about the data"
    }
  }
}

enum Expected: Sendable {
  case layout([ReportField])
  case decode(reportID: Int, fields: [[Int64]])
  case interpret([Int64])
}

struct EvalCase: Sendable {
  let task: EvalTask
  let fixture: String
  let id: String
  let prompt: String
  let expected: Expected
}

struct CaseScore: Sendable, Equatable {
  /// 0〜1。
  let score: Double
  /// 回答から JSON を取り出せたか。
  let parsed: Bool
  let detail: String
}

let systemPrompt = """
  You are an expert in USB HID report descriptors and reports. \
  Answer with a single JSON value only, without explanations.
  """

// MARK: - Case generation

enum CaseGenerator {
  static func cases(
    tasks: [EvalTask],
    fixtures: [Fixture],
    casesPerFixture: Int,
    seed: UInt64
  ) throws -> [EvalCase] {
    var rng = SplitMix64(seed: seed)
    var result: [EvalCase] = []
    for fixture in fixtures {
      let parsed = try ReportDescriptorParser.parse(fixture.bytes)
      for task in tasks {
        switch task {
        case .layout: result.append(layoutCase(fixture, parsed))
        case .decode:
          for i in 0..<casesPerFixture {
            if let item = decodeCase(fixture, parsed, index: i, rng: &rng) { result.append(item) }
          }
        case .interpret:
          for i in 0..<casesPerFixture {
            if let item = interpretCase(fixture, parsed, index: i, rng: &rng) {
              result.append(item)
            }
          }
        }
      }
    }
    return result
  }

  static func layoutCase(_ fixture: Fixture, _ parsed: ParsedDescriptor) -> EvalCase {
    let prompt = """
      Parse this USB HID report descriptor (hex bytes):

      \(HexFormat.format(fixture.bytes))

      List every main item (Input, Output, Feature) in descriptor order as JSON:
      {"fields": [{"type": "input" | "output" | "feature",
        "report_id": <integer, 0 if the descriptor uses no Report ID>,
        "bit_offset": <bit position within the report, not counting the Report ID byte>,
        "report_size": <integer>, "report_count": <integer>,
        "constant": <bool>, "variable": <bool>, "relative": <bool>,
        "logical_min": <integer>, "logical_max": <integer>,
        "usage_page": <integer>, "usages": [<usage IDs as integers>]}]}

      Bit offsets restart at 0 for each combination of type and report ID. \
      For a Usage Minimum/Maximum range you may give "usage_min" and "usage_max" instead of "usages". \
      Use decimal integers.
      """
    return EvalCase(
      task: .layout,
      fixture: fixture.name,
      id: "\(fixture.name)/layout",
      prompt: prompt,
      expected: .layout(parsed.fields)
    )
  }

  static func decodeCase(
    _ fixture: Fixture,
    _ parsed: ParsedDescriptor,
    index: Int,
    rng: inout SplitMix64
  ) -> EvalCase? {
    let layouts = parsed.reports.filter { layout in layout.fields.contains { !$0.isConstant } }
    guard !layouts.isEmpty else { return nil }
    let layout = layouts[Int(rng.next() % UInt64(layouts.count))]
    let (bytes, values) = ReportEncoder.random(layout, hasReportIDs: parsed.hasReportIDs, rng: &rng)

    let table = jsonString(.object(descriptorSummary(fixture.bytes, includeRaw: false)))
    let prompt = """
      This is the parsed layout of a HID report descriptor, as returned by a tool:

      \(table)

      A \(layout.reportType.rawValue) report arrived with these bytes (hex)\
      \(parsed.hasReportIDs ? ". The first byte is the Report ID" : ""):

      \(HexFormat.format(bytes))

      Decode it. Bit offsets do not count the Report ID byte, and bits are little-endian. \
      A field is signed (two's complement) when logical_min < 0. \
      Answer as JSON:
      {"report_id": <integer>, "fields": [[<values>], ...]}
      with one inner list per non-constant field of this report, in the order listed, \
      each holding report_count raw element values (for array fields, the raw index values).
      """
    return EvalCase(
      task: .decode,
      fixture: fixture.name,
      id: "\(fixture.name)/decode/\(index)",
      prompt: prompt,
      expected: .decode(reportID: Int(layout.reportID), fields: values)
    )
  }

  static func interpretCase(
    _ fixture: Fixture,
    _ parsed: ParsedDescriptor,
    index: Int,
    rng: inout SplitMix64
  ) -> EvalCase? {
    let inputs = parsed.reports.filter { layout in
      layout.reportType == .input && layout.fields.contains { !$0.isConstant && $0.isVariable }
    }
    guard !inputs.isEmpty else { return nil }
    // ベンダー定義ページ以外（意味の決まった Usage）のフィールドを持つレポートを優先する。
    let standard = inputs.filter { layout in
      layout.fields.contains { field in
        !field.isConstant && field.isVariable && !field.usages.isEmpty
          && !field.usages.contains(where: isVendor)
      }
    }
    let pool = standard.isEmpty ? inputs : standard
    let layout = pool[Int(rng.next() % UInt64(pool.count))]

    // 少しずつ値が変わるパケット列を作る。
    var elements = ReportEncoder.randomElements(layout, rng: &rng)
    ReportEncoder.stepRelative(&elements, layout: layout, rng: &rng)
    var packets: [CapturedPacket] = []
    var time = 0
    let count = 6 + Int(rng.next() % 7)
    for step in 0..<count {
      if step > 0 {
        ReportEncoder.mutate(&elements, layout: layout, rng: &rng)
        time += 8 + Int(rng.next() % 33)
      }
      let bytes = ReportEncoder.encode(elements, layout: layout, hasReportIDs: parsed.hasReportIDs)
      if let last = packets.last, last.bytes == bytes {
        packets[packets.count - 1].repeatCount += 1
      } else {
        packets.append(
          CapturedPacket(timeMs: time, bytes: bytes, repeatCount: 1 + Int(rng.next() % 3))
        )
      }
    }
    let capture = CaptureResult(
      started: true,
      packets: packets,
      rawPacketCount: packets.reduce(0) { $0 + $1.repeatCount },
      truncated: false
    )

    // 質問は数値で答えられるものに限る。
    let decoded = packets.map { packet in
      keyedValues(ReportDecoder.decode(packet.bytes, type: .input, descriptor: parsed).values)
        .compactMap { key, value in
          value.value.map { (key, $0, value.relative == true, value.usage.hasPrefix("Vendor ")) }
        }
    }
    guard let keys = decoded.first?.map(\.0), !keys.isEmpty else { return nil }
    func series(_ key: String) -> [(time: Int, value: Int64, repeats: Int)] {
      zip(packets, decoded).compactMap { packet, values in
        values.first { $0.0 == key }.map { (packet.timeMs, $0.1, packet.repeatCount) }
      }
    }
    let vendorKeys = Set(decoded.first?.filter { $0.3 }.map(\.0) ?? [])
    func pick(_ candidates: [String]) -> String {
      var pool = candidates.isEmpty ? keys : candidates
      // ベンダー定義の値は、ほかに候補がないときだけ使う。
      let standard = pool.filter { !vendorKeys.contains($0) }
      if !standard.isEmpty { pool = standard }
      return pool[Int(rng.next() % UInt64(pool.count))]
    }
    // 変化のある値を優先して選ぶ。
    let changing = keys.filter { Set(series($0).map(\.value)).count > 1 }
    let relative = decoded.first?.filter { $0.2 }.map(\.0) ?? []

    let sumKey = pick(relative.filter(changing.contains).isEmpty ? changing : relative)
    let sum = series(sumKey).reduce(Int64(0)) { $0 + $1.value * Int64($1.repeats) }

    let firstKey = pick(changing)
    let firstSeries = series(firstKey)
    let target = firstSeries[Int(rng.next() % UInt64(firstSeries.count))].value
    let firstTime = Int64(firstSeries.first { $0.value == target }?.time ?? 0)

    let maxKey = pick(changing)
    let maxValue = series(maxKey).map(\.value).max() ?? 0

    let prompt = """
      A tool recorded input reports from a HID device. Each packet's "values" are decoded fields; \
      "repeat" means the same report arrived that many times in a row (absent means 1).

      \(jsonString(summarizeCapture(capture, descriptor: parsed, includeRaw: false, changesOnly: false)))

      Answer these questions:
      1. What is the sum of "\(sumKey)" over all reports received, counting repeats?
      2. What is the t_ms of the first packet in which "\(firstKey)" equals \(target)?
      3. What is the largest value of "\(maxKey)"?

      Answer as JSON: {"answers": [<integer>, <integer>, <integer>]}
      """
    return EvalCase(
      task: .interpret,
      fixture: fixture.name,
      id: "\(fixture.name)/interpret/\(index)",
      prompt: prompt,
      expected: .interpret([sum, firstTime, maxValue])
    )
  }
}

// MARK: - Scoring

enum Scorer {
  static func score(_ answer: String, expected: Expected) -> CaseScore {
    guard let value = AnswerParser.json(from: answer) else {
      return CaseScore(score: 0, parsed: false, detail: "no JSON found in the answer")
    }
    switch expected {
    case .layout(let fields): return scoreLayout(value, expected: fields)
    case .decode(let reportID, let fields):
      return scoreDecode(value, reportID: reportID, expected: fields)
    case .interpret(let answers): return scoreInterpret(value, expected: answers)
    }
  }

  /// フィールドを (type, report_id, bit_offset) で対応付け、属性ごとに採点する。
  /// 余計なフィールドを出した場合も分母が増えて減点になる。
  static func scoreLayout(_ value: Value, expected: [ReportField]) -> CaseScore {
    guard let predicted = value.objectValue?["fields"]?.arrayValue ?? value.arrayValue else {
      return CaseScore(score: 0, parsed: false, detail: "missing \"fields\" array")
    }
    var unmatched = Array(predicted.compactMap(\.objectValue))
    var total = 0.0
    var exact = 0
    for field in expected {
      guard
        let index = unmatched.firstIndex(where: { candidate in
          candidate["type"]?.stringValue?.lowercased() == field.reportType.rawValue
            && AnswerParser.int(candidate["report_id"]) == Int64(field.reportID)
            && AnswerParser.int(candidate["bit_offset"]) == Int64(field.bitOffset)
        })
      else { continue }
      let candidate = unmatched.remove(at: index)
      var checks: [Double] = [
        AnswerParser.int(candidate["report_size"]) == Int64(field.reportSize) ? 1 : 0,
        AnswerParser.int(candidate["report_count"]) == Int64(field.reportCount) ? 1 : 0,
        candidate["constant"]?.boolValue == field.isConstant ? 1 : 0,
        candidate["variable"]?.boolValue == field.isVariable ? 1 : 0,
        candidate["relative"]?.boolValue == field.isRelative ? 1 : 0,
      ]
      if !field.isConstant {
        checks.append(
          AnswerParser.int(candidate["logical_min"]) == Int64(field.logicalMinimum) ? 1 : 0
        )
        checks.append(
          AnswerParser.int(candidate["logical_max"]) == Int64(field.logicalMaximum) ? 1 : 0
        )
        if let page = field.usages.first?.page {
          checks.append(AnswerParser.int(candidate["usage_page"]) == Int64(page) ? 1 : 0)
          checks.append(jaccard(Set(field.usages.map { Int64($0.id) }), usageIDs(candidate)))
        }
      }
      // 対応付けられたこと自体（type・report_id・bit_offset が正しい）にも 1 点。
      let score = (1 + checks.reduce(0, +)) / Double(1 + checks.count)
      if score == 1 { exact += 1 }
      total += score
    }
    let denominator = max(expected.count, predicted.count)
    let score = denominator == 0 ? 1 : total / Double(denominator)
    return CaseScore(
      score: score,
      parsed: true,
      detail: "\(exact)/\(expected.count) fields exact, \(predicted.count) predicted"
    )
  }

  static func scoreDecode(_ value: Value, reportID: Int, expected: [[Int64]]) -> CaseScore {
    guard let object = value.objectValue, let fields = object["fields"]?.arrayValue else {
      return CaseScore(score: 0, parsed: false, detail: "missing \"fields\" array")
    }
    var correct = AnswerParser.int(object["report_id"]) == Int64(reportID) ? 1 : 0
    var total = 1
    for (i, elements) in expected.enumerated() {
      let predicted = i < fields.count ? (fields[i].arrayValue ?? [fields[i]]) : []
      for (j, element) in elements.enumerated() {
        total += 1
        if j < predicted.count, AnswerParser.int(predicted[j]) == element { correct += 1 }
      }
    }
    return CaseScore(
      score: Double(correct) / Double(total),
      parsed: true,
      detail: "\(correct)/\(total) values correct (including report_id)"
    )
  }

  static func scoreInterpret(_ value: Value, expected: [Int64]) -> CaseScore {
    guard let answers = value.objectValue?["answers"]?.arrayValue ?? value.arrayValue else {
      return CaseScore(score: 0, parsed: false, detail: "missing \"answers\" array")
    }
    var correct = 0
    for (i, answer) in expected.enumerated() where i < answers.count {
      if AnswerParser.int(answers[i]) == answer { correct += 1 }
    }
    return CaseScore(
      score: Double(correct) / Double(expected.count),
      parsed: true,
      detail: "\(correct)/\(expected.count) answers correct (expected \(expected))"
    )
  }

  private static func usageIDs(_ candidate: [String: Value]) -> Set<Int64> {
    var ids = Set((candidate["usages"]?.arrayValue ?? []).compactMap(AnswerParser.int))
    if let low = AnswerParser.int(candidate["usage_min"]),
      let high = AnswerParser.int(candidate["usage_max"]), low <= high, high - low <= 0xFFFF
    {
      ids.formUnion(low...high)
    }
    return ids
  }

  private static func jaccard(_ a: Set<Int64>, _ b: Set<Int64>) -> Double {
    if a.isEmpty && b.isEmpty { return 1 }
    return Double(a.intersection(b).count) / Double(a.union(b).count)
  }
}

// MARK: - Oracle

/// 正解をそのまま返す「モデル」。採点の仕組みが正しいかを確かめるのに使う。
enum Oracle {
  static func answer(_ expected: Expected) -> String {
    let value: Value
    switch expected {
    case .layout(let fields):
      value = [
        "fields": .array(
          fields.map { field in
            .object([
              "type": .string(field.reportType.rawValue), "report_id": .int(Int(field.reportID)),
              "bit_offset": .int(field.bitOffset), "report_size": .int(field.reportSize),
              "report_count": .int(field.reportCount), "constant": .bool(field.isConstant),
              "variable": .bool(field.isVariable), "relative": .bool(field.isRelative),
              "logical_min": .int(Int(field.logicalMinimum)),
              "logical_max": .int(Int(field.logicalMaximum)),
              "usage_page": .int(Int(field.usages.first?.page ?? 0)),
              "usages": .array(field.usages.map { .int(Int($0.id)) }),
            ])
          }
        )
      ]
    case .decode(let reportID, let fields):
      value = [
        "report_id": .int(reportID),
        "fields": .array(fields.map { .array($0.map { .int(Int($0)) }) }),
      ]
    case .interpret(let answers): value = ["answers": .array(answers.map { .int(Int($0)) })]
    }
    return jsonString(value)
  }
}

private func isVendor(_ usage: Usage) -> Bool { usage.page >= 0xFF00 }

func jsonString(_ value: Value) -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "null"
}
