import HIDFormat

/// 評価に使う Report Descriptor。
struct Fixture: Sendable {
  let name: String
  let summary: String
  let bytes: [UInt8]

  init(name: String, summary: String, hex: [String]) {
    self.name = name
    self.summary = summary
    self.bytes = HexFormat.parse(hex.joined(separator: " ")) ?? []
  }

  init(name: String, summary: String, bytes: [UInt8]) {
    self.name = name
    self.summary = summary
    self.bytes = bytes
  }
}

// 小さく単純なものから、実機（Surface Dial）の大きなものまで並べる。
let builtinFixtures: [Fixture] = [
  Fixture(
    name: "boot-mouse",
    summary: "Boot protocol mouse, no Report ID (50 bytes)",
    hex: [
      "05 01 09 02 a1 01 09 01 a1 00 05 09 19 01 29 03 15 00 25 01 95 03 75 01 81 02",
      "95 01 75 05 81 03 05 01 09 30 09 31 15 81 25 7f 75 08 95 02 81 06 c0 c0",
    ]
  ),
  Fixture(
    name: "boot-keyboard",
    summary: "Boot protocol keyboard: modifier bits, key array, LED output",
    hex: [
      "05 01 09 06 a1 01 05 07 19 e0 29 e7 15 00 25 01 75 01 95 08 81 02 95 01 75 08",
      "81 01 95 05 75 01 05 08 19 01 29 05 91 02 95 01 75 03 91 01 95 06 75 08 15 00",
      "25 65 05 07 19 00 29 65 81 00 c0",
    ]
  ),
  Fixture(
    name: "gamepad",
    summary: "Gamepad with Report ID: 16 buttons, 4 axes, hat switch with null state",
    hex: [
      "05 01 09 05 a1 01 85 01 05 09 19 01 29 10 15 00 25 01 75 01 95 10 81 02 05 01",
      "09 30 09 31 09 32 09 35 15 00 26 ff 00 75 08 95 04 81 02 09 39 15 00 25 07 35",
      "00 46 3b 01 65 14 75 04 95 01 81 42 75 04 95 01 81 03 c0",
    ]
  ),
  Fixture(
    name: "radial-controller",
    summary: "Windows Radial Controller sample: button + 15-bit relative dial",
    hex: [
      "05 01 09 0e a1 01 85 01 05 0d 09 21 a1 00 05 09 09 01 95 01 75 01 15 00 25 01",
      "81 02 05 01 09 37 95 01 75 0f 55 0f 65 14 36 f0 f1 46 10 0e 16 f0 f1 26 10 0e",
      "81 06 c0 c0",
    ]
  ),
  Fixture(
    name: "consumer-feature",
    summary: "Consumer control array (16-bit) plus a vendor feature report",
    hex: [
      "05 0c 09 01 a1 01 85 02 19 00 2a 3c 02 15 00 26 3c 02 75 10 95 01 81 00 85 03",
      "06 00 ff 09 01 15 00 25 ff 75 08 95 02 b1 02 c0",
    ]
  ),
  Fixture(
    name: "surface-dial",
    summary:
      "Real Surface Dial descriptor (488 bytes): nested collections, haptics, vendor reports",
    hex: [
      "05 01 09 0e a1 01 85 01 05 0d 09 21 a1 02 15 00",
      "25 01 75 01 95 01 a1 00 05 09 09 01 81 02 05 0d",
      "09 33 81 02 95 06 81 03 a1 02 05 01 09 37 16 01",
      "80 26 ff 7f 75 10 95 01 81 06 35 00 46 10 0e 15",
      "00 26 10 0e 09 48 b1 02 45 00 c0 55 0e 65 11 46",
      "00 00 26 00 00 09 30 81 42 09 31 46 00 00 26 00",
      "00 81 42 05 0d 09 48 15 3a 25 3a 75 08 55 0f 35",
      "3a 45 3a 81 03 55 00 65 00 35 00 45 00 05 0e 09",
      "01 a1 02 15 00 26 ff 00 09 24 b1 42 09 24 91 42",
      "15 01 25 07 09 20 b1 42 09 21 91 42 25 0a 09 28",
      "b1 42 75 10 26 d0 07 09 25 b1 42 09 25 91 42 85",
      "02 75 20 17 37 00 01 00 27 37 00 01 00 09 22 b1",
      "02 09 11 a1 02 05 0a 95 03 09 03 09 04 09 05 75",
      "08 15 00 25 ff b1 02 c0 05 0e 09 10 a1 02 05 0a",
      "95 01 15 03 25 03 36 03 10 46 03 10 09 03 b1 02",
      "15 04 25 04 36 04 10 46 04 10 09 04 b1 02 15 05",
      "25 05 36 04 10 46 04 10 09 05 b1 02 35 00 45 00",
      "c0 c0 c0 c0 c0 06 07 ff 09 70 a1 01 85 30 15 00",
      "25 ff 95 01 75 08 09 00 91 02 c0 09 71 a1 01 15",
      "00 25 ff 75 08 95 48 85 2a 09 c6 82 02 01 09 c7",
      "92 02 01 95 34 09 c8 b2 03 01 85 2b 09 c9 82 02",
      "01 09 ca 92 02 01 09 cb b2 02 01 17 00 00 00 80",
      "27 ff ff ff 7f 75 20 95 04 85 2c 19 cc 29 cf 81",
      "02 95 04 85 2d 19 d8 29 db 81 02 95 04 19 dc 29",
      "df 91 02 19 e0 29 e3 b1 02 85 2e 19 e4 29 e7 81",
      "02 19 e8 29 eb 91 02 95 0b 19 ec 29 ef b1 02 95",
      "04 85 2f 19 f0 29 f3 81 02 19 f4 29 f7 91 02 19",
      "f8 29 fb b1 02 c0 05 01 09 80 a1 01 85 32 09 82",
      "09 83 15 00 25 01 95 02 75 01 81 02 95 06 81 03",
      "c0 09 72 a1 01 85 31 95 0a 75 08 15 00 25 ff 09", "c6 81 02 09 c7 91 02 c0",
    ]
  ),
]
