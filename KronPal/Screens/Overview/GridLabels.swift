import SwiftUI

extension Store {
  func timeRange(_ item: AgendaItem) -> String {
    func time(_ date: Date) -> String {
      String(
        format: "%02d:%02d", calendar.component(.hour, from: date),
        calendar.component(.minute, from: date))
    }
    return time(item.start) + "–" + time(item.end)
  }
}

/// Where the circle of a task sits in its block, for drawing it and for clicks on it.
struct MarkLayout {
  let tiny: Bool, narrow: Bool
  let size: CGFloat, inset: CGFloat, top: CGFloat
  /// Reaches the corner of the block, but leaves at least half of its width for opening the task.
  let target: CGRect
  init(width: CGFloat, height: CGFloat) {
    tiny = height < 16
    narrow = width < 82
    size = tiny || narrow ? 8 : 11
    inset = tiny || narrow ? 3 : 7
    top = min(7, max(0, (height - 15) / 2))
    target = CGRect(
      x: 0, y: 0, width: min(width / 2, inset + size + 5), height: min(height, top + size + 6))
  }
}

/// Time set aside, lighter than a task because it is still open what happens in it.
struct BlockLabel: View {
  let name: String
  let range: String
  let hue: Tone
  let selected: Bool
  let height: CGFloat
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 7)
    VStack(alignment: .leading, spacing: 1) {
      Text(name).font(.system(size: height < 16 ? 9 : 12, weight: .medium))
        .lineLimit(height >= 59 ? 2 : 1)
      if height >= 44 { Text(range).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8) }
    }.foregroundStyle(hue.ink).padding(.leading, 11).padding(.trailing, 5)
      .padding(.vertical, min(7, max(0, (height - 15) / 2)))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(alignment: .leading) { hue.ink.opacity(0.7).frame(width: 4) }
      .background(hue.tint.opacity(0.5)).clipShape(shape)
      .overlay {
        shape.strokeBorder(hue.ink.opacity(selected ? 1 : 0.4), lineWidth: selected ? 1.5 : 1)
      }
  }
}

struct GridLabel: View {
  @Environment(Store.self) var store
  let item: AgendaItem
  let height: CGFloat
  let width: CGFloat
  let range: String

  var body: some View {
    let task = store.task(item.id)
    let hue = store.color(item)
    let done = task?.done == true
    let layout = MarkLayout(width: width, height: height)
    let (tiny, narrow, inset) = (layout.tiny, layout.narrow, layout.inset)
    let shape = RoundedRectangle(cornerRadius: 7)
    if case .event(let event) = item, event.kind != .event {
      Text(item.label).font(.system(size: tiny ? 9 : 12)).lineLimit(1)
        .foregroundStyle(KP.secondary).padding(.horizontal, inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay { shape.strokeBorder(KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
    } else {
      HStack(alignment: .top, spacing: narrow ? 2 : 5) {
        if task != nil {
          DoneMark(
            done: task.map(store.ticked) == true, color: hue.ink, size: layout.size, weight: .medium,
            part: task.flatMap { store.stepCount(of: $0)?.part })
        } else {
          Capsule().fill(hue.ink).frame(width: 3)
        }
        VStack(alignment: .leading, spacing: 1) {
          Text(item.label).font(.system(size: tiny ? 9 : narrow ? 10 : 12))
            .lineLimit(height >= 59 ? 2 : 1).minimumScaleFactor(0.94)
          if height >= 44 && !narrow {
            Text(range).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
          }
        }.foregroundStyle(done ? KP.secondary : hue.ink)
      }.padding(.horizontal, inset).padding(.vertical, layout.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(done ? KP.raised : hue.tint, in: shape)
        .animation(KP.motion(.smooth(duration: 0.3)), value: done)
    }
  }
}
