import SwiftUI

struct DayStrip: View {
  @Environment(Store.self) var store
  /// Only this many hours, beginning with the current one. Nil for the whole working day.
  var hours: Int?

  var body: some View {
    let open = store.data.openMinute / 60
    let close = (store.data.closeMinute + 59) / 60
    let current = Int(minute(store.minute)) / 60
    let first = hours.map { max(open, min(current, close - $0)) } ?? open
    let end = hours.map { min(close, first + $0) } ?? close
    // Time set aside lies behind what is planned in it.
    let all = store.agenda(on: store.today)
    let items = all.filter(\.isBlock) + all.filter { !$0.isBlock }
    let now = minute(store.minute)
    GeometryReader { geo in
      let step = (geo.size.width + 4) / CGFloat(max(1, end - first))
      HStack(spacing: 4) {
        ForEach(first..<end, id: \.self) { hour in
          VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .leading) {
              KP.raised
              ForEach(items) { item in
                let left = max(0, minute(item.start) - Double(hour * 60))
                let right = min(60, minute(item.end) - Double(hour * 60))
                if right > left, let color = color(item) {
                  color.frame(width: (step - 4) * (right - left) / 60)
                    .offset(x: (step - 4) * left / 60)
                }
              }
            }.frame(width: step - 4, height: 14).clipShape(RoundedRectangle(cornerRadius: 2))
            Text(String(hour)).font(.system(size: 13)).foregroundStyle(KP.secondary)
          }
        }
      }.padding(.top, 8)
      if now >= Double(first * 60), now < Double(end * 60) {
        KP.now.frame(width: 2, height: 30).offset(x: step * (now / 60 - Double(first)) - 2)
      }
    }.frame(height: 48)
  }

  private func minute(_ date: Date) -> Double {
    if date < store.today { return 0 }
    if date >= store.day(1) { return 1440 }
    return Double(
      store.calendar.component(.hour, from: date) * 60
        + store.calendar.component(.minute, from: date))
  }

  private func color(_ item: AgendaItem) -> Color? {
    switch item {
    case .task(let task): store.color(task).ink
    case .block(let block, _): store.color(block).ink.opacity(0.4)
    case .event(let event):
      event.allDay || event.kind == .rest
        ? nil : event.kind == .travel ? KP.control : store.color(event).ink
    }
  }
}
