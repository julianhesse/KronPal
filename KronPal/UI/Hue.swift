import SwiftUI

/// A color for a project or calendar: one from the palette by name, or a custom one as `#rrggbb`.
nonisolated struct Hue: RawRepresentable, Codable, Hashable {
  var rawValue: String
  init(rawValue: String) { self.rawValue = rawValue }
  init(rgb: Int) { rawValue = String(format: "#%06x", rgb) }

  static let pink = Hue(rawValue: "pink"), red = Hue(rawValue: "red"),
    orange = Hue(rawValue: "orange"), yellow = Hue(rawValue: "yellow"),
    green = Hue(rawValue: "green"), teal = Hue(rawValue: "teal"), blue = Hue(rawValue: "blue"),
    purple = Hue(rawValue: "purple")

  /// Every color to choose from, in the order shown. Names are saved with projects, so keep them.
  /// Colors must be light enough to be read as text on their own dark tint.
  static let palette: [(hue: Hue, rgb: Int)] = [
    (.pink, 0xf78fc8), (Hue(rawValue: "cherry"), 0xff7fa0), (.red, 0xff7b72),
    (Hue(rawValue: "flamingo"), 0xf0a89d), (Hue(rawValue: "tangerine"), 0xff8c55),
    (.orange, 0xee9a3a), (Hue(rawValue: "mango"), 0xffbb5c), (.yellow, 0xe8cf4a),
    (Hue(rawValue: "sand"), 0xddd08f), (Hue(rawValue: "avocado"), 0xc3d94e),
    (Hue(rawValue: "pistachio"), 0xaccb84), (.green, 0x86d352),
    (Hue(rawValue: "emerald"), 0x55c47a),
    (Hue(rawValue: "mint"), 0x86e0b8), (.teal, 0x4fd0c8), (Hue(rawValue: "sky"), 0x86d9f7),
    (.blue, 0x56aff4), (Hue(rawValue: "cobalt"), 0x86a6ff), (Hue(rawValue: "lavender"), 0xb4bbea),
    (Hue(rawValue: "indigo"), 0xa297ff), (.purple, 0xc39bff), (Hue(rawValue: "wisteria"), 0xd9c3f2),
    (Hue(rawValue: "grape"), 0xdd8af2), (Hue(rawValue: "cocoa"), 0xc99e8a),
    (Hue(rawValue: "graphite"), 0xa8a8ae), (Hue(rawValue: "birch"), 0xcfc2ae),
  ]
  private static let named = Dictionary(uniqueKeysWithValues: palette.map { ($0.hue, $0.rgb) })
  /// Hand-picked backgrounds. All other colors get a darkened version of themselves.
  private static let tints: [Hue: Int] = [
    .blue: 0x18364d, .orange: 0x4e310c, .green: 0x28451a, .purple: 0x38205c, .red: 0x4d2522,
    .pink: 0x4a2b3c, .yellow: 0x463e16, .teal: 0x183e3c,
  ]

  var isCustom: Bool { Self.named[self] == nil }
  /// The color as picked. Unknown names, such as from a newer version, are shown in blue.
  var rgb: Int { Self.named[self] ?? Self.parse(rawValue) ?? 0x56aff4 }
  /// The color as used in the interface.
  @MainActor var tone: Tone {
    guard let ink = Self.named[self] else { return Tone(rgb: rgb) }
    return Self.tints[self].map { Tone(ink: KP.rgb(ink), tint: KP.rgb($0)) } ?? Tone(rgb: ink)
  }
  @MainActor var ink: Color { tone.ink }

  /// Reads a six digit hex color, with or without the leading #.
  static func parse(_ text: String) -> Int? {
    var digits = Substring(text.trimmingCharacters(in: .whitespaces))
    if digits.first == "#" { digits.removeFirst() }
    guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
    return Int(digits, radix: 16)
  }
}

/// Hue, saturation and brightness from 0 to 1.
struct HSB: Equatable {
  var h: Double, s: Double, b: Double
}
extension HSB {
  init(rgb: Int) {
    let c = [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
    let top = c.max()!, range = top - c.min()!
    b = top
    s = top == 0 ? 0 : range / top
    guard range > 0 else {
      h = 0
      return
    }
    let sector =
      top == c[0]
      ? (c[1] - c[2]) / range : top == c[1] ? (c[2] - c[0]) / range + 2 : (c[0] - c[1]) / range + 4
    h = (sector < 0 ? sector + 6 : sector) / 6
  }
  var rgb: Int {
    [5.0, 3, 1].reduce(0) { value, n in
      let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
      let channel = b * (1 - s * max(0, min(k, 4 - k, 1)))
      return value << 8 | Int((channel * 255).rounded())
    }
  }
}
