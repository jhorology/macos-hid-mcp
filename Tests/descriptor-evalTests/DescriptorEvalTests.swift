import HIDDescriptor
import MCP
import Testing

@testable import descriptor_eval

@Suite("descriptor-eval") struct DescriptorEvalTests {
  private func allCases(seed: UInt64 = 1) throws -> [EvalCase] {
    try CaseGenerator.cases(
      tasks: EvalTask.allCases,
      fixtures: builtinFixtures,
      casesPerFixture: 3,
      seed: seed
    )
  }

  @Test("every built-in descriptor parses") func fixturesParse() throws {
    for fixture in builtinFixtures {
      #expect(!fixture.bytes.isEmpty, "\(fixture.name)")
      _ = try ReportDescriptorParser.parse(fixture.bytes)
    }
    #expect(builtinFixtures.first { $0.name == "surface-dial" }?.bytes.count == 488)
  }

  @Test("the oracle scores 100% on every case") func oracle() throws {
    let cases = try allCases()
    // consumer-feature has no variable input field, so it has no interpret cases.
    #expect(cases.count == builtinFixtures.count * 7 - 3)
    for item in cases {
      let score = Scorer.score(Oracle.answer(item.expected), expected: item.expected)
      #expect(score.score == 1, "\(item.id): \(score.detail)")
    }
  }

  @Test("cases are deterministic for a seed") func deterministic() throws {
    #expect(try allCases(seed: 7).map(\.prompt) == allCases(seed: 7).map(\.prompt))
    #expect(try allCases(seed: 7).map(\.prompt) != allCases(seed: 8).map(\.prompt))
  }

  @Test("encoded reports decode back to the same values") func roundTrip() throws {
    var rng = SplitMix64(seed: 3)
    for fixture in builtinFixtures {
      let parsed = try ReportDescriptorParser.parse(fixture.bytes)
      for layout in parsed.reports {
        let (bytes, values) = ReportEncoder.random(
          layout,
          hasReportIDs: parsed.hasReportIDs,
          rng: &rng
        )
        let payload = parsed.hasReportIDs ? Array(bytes.dropFirst()) : bytes
        let decoded = ReportEncoder.valueFields(layout).map { field in
          (0..<field.reportCount).map { i in
            ReportDecoder.extract(
              payload,
              bitOffset: field.bitOffset + i * field.reportSize,
              bitSize: field.reportSize,
              signed: field.isSigned
            )
          }
        }
        #expect(decoded == values.map { $0.map(Optional.some) }, "\(fixture.name)")
      }
    }
  }

  @Test("partial and malformed answers get partial or zero scores") func partialScores() {
    let expected = Expected.decode(reportID: 1, fields: [[0], [2]])
    #expect(Scorer.score(#"{"report_id": 1, "fields": [[0], [2]]}"#, expected: expected).score == 1)
    #expect(
      Scorer.score(#"{"report_id": 1, "fields": [[0], [3]]}"#, expected: expected).score.isClose(
        to: 2.0 / 3.0
      )
    )
    #expect(Scorer.score("I think the dial moved.", expected: expected).parsed == false)

    let interpret = Expected.interpret([5, 40, 3])
    #expect(
      Scorer.score(#"{"answers": [5, "40", 2]}"#, expected: interpret).score.isClose(to: 2.0 / 3.0)
    )
  }

  @Test("JSON is extracted from thinking, code fences and prose") func extraction() {
    #expect(AnswerParser.json(from: "<think>{\"no\": 1}</think>\n{\"a\": 1}") == ["a": 1])
    #expect(
      AnswerParser.json(from: "Here:\n```json\n{\"a\": [1, 2]}\n```\nDone.") == ["a": [1, 2]]
    )
    #expect(AnswerParser.json(from: "The result is {\"a\": 2} as requested.") == ["a": 2])
    #expect(AnswerParser.json(from: "no json") == nil)
    #expect(AnswerParser.int(.string("0x1F")) == 31)
    #expect(AnswerParser.int(.double(3.0)) == 3)
    #expect(AnswerParser.int(.double(3.5)) == nil)
  }
}

extension Double { fileprivate func isClose(to other: Double) -> Bool { abs(self - other) < 1e-9 } }

@Suite("descriptor-eval case realism") struct CaseRealismTests {
  @Test("random values stay within a 16-bit wide window") func realisticValues() throws {
    var rng = SplitMix64(seed: 5)
    let dial = try #require(builtinFixtures.first { $0.name == "surface-dial" })
    let parsed = try ReportDescriptorParser.parse(dial.bytes)
    for layout in parsed.reports {
      let fields = ReportEncoder.valueFields(layout)
      for field in fields {
        let range = ReportEncoder.realisticRange(field)
        #expect(range.upperBound - range.lowerBound <= 65_535)
      }
      for _ in 0..<20 {
        let values = ReportEncoder.randomElements(layout, rng: &rng)
        for (field, elements) in zip(fields, values) {
          #expect(elements.allSatisfy(ReportEncoder.realisticRange(field).contains))
        }
      }
    }
  }

  @Test("interpret questions avoid vendor-defined values when others exist")
  func noVendorQuestions() throws {
    let dial = try #require(builtinFixtures.first { $0.name == "surface-dial" })
    let cases = try CaseGenerator.cases(
      tasks: [.interpret],
      fixtures: [dial],
      casesPerFixture: 20,
      seed: 1
    )
    for item in cases {
      let questions = item.prompt.components(separatedBy: "Answer these questions:").last ?? ""
      #expect(!questions.contains("Vendor 0x"), "\(item.id)")
    }
  }
}

@Suite("descriptor-eval relative values") struct RelativeValueTests {
  @Test("relative values move a few steps per packet") func smallSteps() throws {
    let fixture = try #require(builtinFixtures.first { $0.name == "radial-controller" })
    let parsed = try ReportDescriptorParser.parse(fixture.bytes)
    let layout = try #require(parsed.report(type: .input, id: 1))
    var rng = SplitMix64(seed: 9)
    var values = ReportEncoder.randomElements(layout, rng: &rng)
    ReportEncoder.stepRelative(&values, layout: layout, rng: &rng)
    for _ in 0..<50 {
      #expect((-3...3).contains(values[1][0]))
      ReportEncoder.mutate(&values, layout: layout, rng: &rng)
    }
  }
}
