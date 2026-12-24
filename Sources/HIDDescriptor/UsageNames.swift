// HID Usage Tables の一部。表にない Usage は 16 進で表示する。
// 必要に応じて追加していく。

public enum UsageNames {
  public static func pageName(_ page: UInt16) -> String {
    if let name = pages[page] { return name }
    if page >= 0xFF00 { return "Vendor 0x\(hex(page))" }
    return "Page 0x\(hex(page))"
  }

  public static func name(of usage: Usage) -> String {
    let page = pageName(usage.page)
    switch usage.page {
    case 0x09: return "\(page):\(usage.id)"  // Button N
    case 0x0A: return "\(page):\(usage.id)"  // Ordinal N
    default:
      if let name = usages[usage.page]?[usage.id] { return "\(page):\(name)" }
      return "\(page):0x\(hex(usage.id))"
    }
  }

  private static func hex(_ value: UInt16) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
  }

  static let pages: [UInt16: String] = [
    0x01: "Generic Desktop", 0x02: "Simulation", 0x03: "VR", 0x04: "Sport", 0x05: "Game",
    0x06: "Generic Device", 0x07: "Keyboard", 0x08: "LED", 0x09: "Button", 0x0A: "Ordinal",
    0x0B: "Telephony", 0x0C: "Consumer", 0x0D: "Digitizer", 0x0E: "Haptics", 0x0F: "PID",
    0x10: "Unicode", 0x12: "Eye and Head Tracker", 0x14: "Auxiliary Display", 0x20: "Sensor",
    0x40: "Medical", 0x41: "Braille", 0x59: "Lighting", 0x80: "Monitor", 0x84: "Power",
    0x85: "Battery System", 0x8C: "Barcode Scanner", 0x8D: "Scale", 0x8E: "MSR",
    0x90: "Camera Control", 0x91: "Arcade", 0xF1D0: "FIDO",
  ]

  static let usages: [UInt16: [UInt16: String]] = [
    0x01: [
      0x01: "Pointer", 0x02: "Mouse", 0x04: "Joystick", 0x05: "Gamepad", 0x06: "Keyboard",
      0x07: "Keypad", 0x08: "Multi-axis Controller", 0x0E: "System Multi-Axis Controller",
      0x30: "X", 0x31: "Y", 0x32: "Z", 0x33: "Rx", 0x34: "Ry", 0x35: "Rz", 0x36: "Slider",
      0x37: "Dial", 0x38: "Wheel", 0x39: "Hat Switch", 0x3A: "Counted Buffer", 0x3B: "Byte Count",
      0x3C: "Motion Wakeup", 0x3D: "Start", 0x3E: "Select", 0x40: "Vx", 0x41: "Vy", 0x42: "Vz",
      0x43: "Vbrx", 0x44: "Vbry", 0x45: "Vbrz", 0x46: "Vno", 0x48: "Resolution Multiplier",
      0x80: "System Control", 0x81: "System Power Down", 0x82: "System Sleep",
      0x83: "System Wake Up",
    ],
    0x08: [
      0x01: "Num Lock", 0x02: "Caps Lock", 0x03: "Scroll Lock", 0x04: "Compose", 0x05: "Kana",
    ],
    0x0C: [
      0x01: "Consumer Control", 0x30: "Power", 0x40: "Menu", 0x6F: "Brightness Increment",
      0x70: "Brightness Decrement", 0xB0: "Play", 0xB1: "Pause", 0xB5: "Scan Next Track",
      0xB6: "Scan Previous Track", 0xB7: "Stop", 0xCD: "Play/Pause", 0xE2: "Mute",
      0xE9: "Volume Increment", 0xEA: "Volume Decrement", 0x238: "AC Pan",
    ],
    0x0D: [
      0x01: "Digitizer", 0x02: "Pen", 0x04: "Touch Screen", 0x05: "Touch Pad", 0x20: "Stylus",
      0x21: "Puck", 0x22: "Finger", 0x30: "Tip Pressure", 0x32: "In Range", 0x33: "Touch",
      0x42: "Tip Switch", 0x47: "Confidence", 0x48: "Width", 0x49: "Height",
      0x51: "Contact Identifier", 0x54: "Contact Count", 0x55: "Contact Count Maximum",
    ],
    0x0E: [
      0x01: "Simple Haptic Controller", 0x10: "Waveform List", 0x11: "Duration List",
      0x20: "Auto Trigger", 0x21: "Manual Trigger", 0x22: "Auto Trigger Associated Control",
      0x23: "Intensity", 0x24: "Repeat Count", 0x25: "Retrigger Period",
      0x26: "Waveform Vendor Page", 0x27: "Waveform Vendor ID", 0x28: "Waveform Cutoff Time",
      0x1001: "Waveform None", 0x1002: "Waveform Stop", 0x1003: "Waveform Click",
      0x1004: "Waveform Buzz Continuous", 0x1005: "Waveform Rumble Continuous",
      0x1006: "Waveform Press", 0x1007: "Waveform Release",
    ],
  ]
}
