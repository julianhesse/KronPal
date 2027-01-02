import SwiftUI

nonisolated enum KP {
  static func rgb(_ n: Int) -> Color {
    Color(
      red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
  }
  static let canvas = Color.black, surface = rgb(0x141416), raised = rgb(0x242427),
    control = rgb(0x3a3a3e), line = rgb(0x2a2a2e), secondary = rgb(0xa6a6ad), focus = rgb(0x80dc8d),
    focusTint = rgb(0x17331c), now = rgb(0xff453a), urgent = rgb(0xffa196), warning = rgb(0xf5d154),
    warningTint = rgb(0x332b0f)
  static func time(_ d: Date) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: d)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }
  static func duration(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes)m" }
    return "\(minutes/60)h" + (minutes % 60 == 0 ? "" : String(format: " %02dm", minutes % 60))
  }
}
/// A readable text color with its matching dark background.
struct Tone {
  let ink: Color, tint: Color
}
extension Tone {
  /// Fits any color, such as one from Apple Calendar, to the dark interface. Dark colors are
  /// lightened until they can be read on their own background.
  init(rgb: Int) {
    let (r, g, b) = Self.readable(rgb)
    ink = Color(red: r, green: g, blue: b)
    tint = Color(red: r * 0.3, green: g * 0.3, blue: b * 0.3)
  }
  static func readable(_ rgb: Int) -> (Double, Double, Double) {
    var c = [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
    while luminance(c) < 0.35 { c = c.map { $0 + (1 - $0) * 0.08 } }
    return (c[0], c[1], c[2])
  }
  static func luminance(_ c: [Double]) -> Double {
    let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
  }
}
extension Store {
  func tone(_ source: SyncSource) -> Tone {
    data.sync.colors[source.id]?.tone ?? Tone(rgb: source.color)
  }
  /// The project decides. Reminders without a project use the color of their list.
  func color(_ item: WorkItem) -> Tone {
    project(item.projectID)?.color.tone ?? source(item.listID).map(tone) ?? Hue.blue.tone
  }
  func color(_ event: Appointment) -> Tone {
    source(event.calendarID).map(tone) ?? Hue.purple.tone
  }
  func color(_ block: TimeBlock) -> Tone {
    project(block.projectID)?.color.tone ?? Hue.blue.tone
  }
  func color(_ item: AgendaItem) -> Tone {
    switch item {
    case .task(let task): color(task)
    case .event(let event): color(event)
    case .block(let block, _): color(block)
    }
  }
  func color(_ draft: TaskDraft) -> Tone {
    guard var item = task(draft.taskID) else {
      return project(draft.projectID)?.color.tone ?? Hue.blue.tone
    }
    item.projectID = draft.projectID
    return color(item)
  }
}
