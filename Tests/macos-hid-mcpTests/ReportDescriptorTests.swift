import HIDDescriptor
import Testing

enum SampleDescriptors {
  /// Windows の Radial Controller（Surface Dial 相当）のサンプル。Button 1 bit + Dial 15 bit（相対・符号付き）。
  static let radialController: [UInt8] = [
    0x05, 0x01, 0x09, 0x0E, 0xA1, 0x01, 0x85, 0x01, 0x05, 0x0D, 0x09, 0x21, 0xA1, 0x00, 0x05, 0x09,
    0x09, 0x01, 0x95, 0x01, 0x75, 0x01, 0x15, 0x00, 0x25, 0x01, 0x81, 0x02, 0x05, 0x01, 0x09, 0x37,
    0x95, 0x01, 0x75, 0x0F, 0x55, 0x0F, 0x65, 0x14, 0x36, 0xF0, 0xF1, 0x46, 0x10, 0x0E, 0x16, 0xF0,
    0xF1, 0x26, 0x10, 0x0E, 0x81, 0x06, 0xC0, 0xC0,
  ]

  /// Boot protocol のマウス（Report ID なし）。
  static let bootMouse: [UInt8] = [
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x09, 0x01, 0xA1, 0x00, 0x05, 0x09, 0x19, 0x01, 0x29, 0x03,
    0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
    0xC0, 0xC0,
  ]

  /// Consumer Control の Array フィールド（Report ID 2）と、Feature レポート（Report ID 3）。
  static let consumerWithFeature: [UInt8] = [
    0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x02, 0x19, 0x00, 0x2A, 0x3C, 0x02, 0x15, 0x00, 0x26,
    0x3C, 0x02, 0x75, 0x10, 0x95, 0x01, 0x81, 0x00, 0x85, 0x03, 0x06, 0x00, 0xFF, 0x09, 0x01, 0x15,
    0x00, 0x25, 0xFF, 0x75, 0x08, 0x95, 0x02, 0xB1, 0x02, 0xC0,
  ]
}

@Suite("ReportDescriptorParser") struct ReportDescriptorParserTests {
  @Test("parses the radial controller layout") func radialController() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.radialController)
    #expect(parsed.hasReportIDs)
    #expect(parsed.applicationUsages == [Usage(page: 0x01, id: 0x0E)])

    let report = try #require(parsed.report(type: .input, id: 1))
    #expect(report.bitLength == 16)
    #expect(report.byteLength(hasReportIDs: true) == 3)
    #expect(report.fields.count == 2)

    let dial = report.fields[1]
    #expect(dial.bitOffset == 1)
    #expect(dial.reportSize == 15)
    #expect(dial.logicalMinimum == -3600)
    #expect(dial.logicalMaximum == 3600)
    #expect(dial.isRelative)
    #expect(dial.usages == [Usage(page: 0x01, id: 0x37)])
    #expect(
      dial.collectionPath.map(\.name) == [
        "Generic Desktop:System Multi-Axis Controller", "Digitizer:Puck",
      ]
    )
  }

  @Test("assigns bit offsets and usage ranges without report IDs") func bootMouse() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.bootMouse)
    #expect(!parsed.hasReportIDs)
    let report = try #require(parsed.report(type: .input, id: 0))
    #expect(report.fields.map(\.bitOffset) == [0, 3, 8])
    #expect(report.fields[0].usages.map(\.name) == ["Button:1", "Button:2", "Button:3"])
    #expect(report.fields[1].isConstant)
    #expect(report.fields[2].logicalMinimum == -127)
  }

  @Test("reinterprets an unsigned logical maximum written as one byte")
  func unsignedLogicalMaximum() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.consumerWithFeature)
    let feature = try #require(parsed.report(type: .feature, id: 3))
    #expect(feature.fields[0].logicalMaximum == 255)
    #expect(feature.fields[0].usages == [Usage(page: 0xFF00, id: 1)])
  }

  @Test("rejects malformed descriptors") func malformed() {
    #expect(throws: DescriptorParseError.truncatedItem(offset: 0)) {
      try ReportDescriptorParser.parse([0x06, 0x01])
    }
    #expect(throws: DescriptorParseError.unbalancedCollection(offset: 0)) {
      try ReportDescriptorParser.parse([0xC0])
    }
    #expect(throws: DescriptorParseError.popWithoutPush(offset: 0)) {
      try ReportDescriptorParser.parse([0xB4])
    }
  }
}

@Suite("ReportDecoder") struct ReportDecoderTests {
  @Test("decodes signed relative dial values") func dial() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.radialController)

    let right = ReportDecoder.decode([0x01, 0x04, 0x00], type: .input, descriptor: parsed)
    #expect(right.values.map(\.value) == [0, 2])
    #expect(right.values[1].usage == "Generic Desktop:Dial")
    #expect(right.values[1].relative == true)

    let left = ReportDecoder.decode([0x01, 0xFE, 0xFF], type: .input, descriptor: parsed)
    #expect(left.values.map(\.value) == [0, -1])

    let press = ReportDecoder.decode([0x01, 0x01, 0x00], type: .input, descriptor: parsed)
    #expect(press.values.map(\.value) == [1, 0])
    #expect(press.warning == nil)
  }

  @Test("decodes array fields into selected usages") func arrayField() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.consumerWithFeature)
    let decoded = ReportDecoder.decode([0x02, 0xE9, 0x00], type: .input, descriptor: parsed)
    #expect(
      decoded.values == [
        DecodedValue(usage: "Consumer:Consumer Control", selected: ["Consumer:Volume Increment"])
      ]
    )

    let released = ReportDecoder.decode([0x02, 0x00, 0x00], type: .input, descriptor: parsed)
    #expect(released.values.first?.selected == [])
  }

  @Test("warns about unknown report IDs and short reports") func warnings() throws {
    let parsed = try ReportDescriptorParser.parse(SampleDescriptors.radialController)
    #expect(ReportDecoder.decode([0x09, 0x00], type: .input, descriptor: parsed).warning != nil)
    #expect(ReportDecoder.decode([0x01, 0x00], type: .input, descriptor: parsed).warning != nil)
  }

  @Test("extracts little-endian bit fields") func extract() {
    #expect(ReportDecoder.extract([0b1011_0000], bitOffset: 4, bitSize: 4, signed: false) == 11)
    #expect(ReportDecoder.extract([0b1011_0000], bitOffset: 4, bitSize: 4, signed: true) == -5)
    #expect(
      ReportDecoder.extract([0x34, 0x12], bitOffset: 0, bitSize: 16, signed: false) == 0x1234
    )
    #expect(ReportDecoder.extract([0x00], bitOffset: 4, bitSize: 8, signed: false) == nil)
  }
}
