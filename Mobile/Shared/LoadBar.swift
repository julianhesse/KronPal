import SwiftUI
import WidgetKit

/// How full the day is, one segment for each hour. The last ones are the buffer.
struct LoadBar: View {
  let store: Store
  var spacing: CGFloat = 3
  var height: CGFloat = 8
  var empty: Color = KP.control
  var body: some View {
    let load = store.capacity(on: store.today)
    let total = max(60, store.data.closeMinute - store.data.openMinute)
    let hours = Int(ceil(Double(total) / 60))
    HStack(spacing: spacing) {
      ForEach(0..<hours, id: \.self) { hour in
        let fill = min(1, max(0, Double(load.minutes) / 60 - Double(hour)))
        let isBuffer = Double(hour) >= Double(hours) * 0.8
        RoundedRectangle(cornerRadius: 2).fill(isBuffer ? .clear : empty).overlay {
          if isBuffer {
            RoundedRectangle(cornerRadius: 2).strokeBorder(
              empty, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
          }
        }.overlay(alignment: .leading) {
          GeometryReader { g in
            Rectangle().fill(isBuffer ? KP.warning : KP.focus).frame(width: g.size.width * fill)
          }
        }.clipShape(RoundedRectangle(cornerRadius: 2))
      }
    }.frame(height: height).widgetAccentable()
  }
}
