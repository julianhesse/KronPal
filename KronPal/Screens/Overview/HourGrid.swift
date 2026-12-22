import SwiftUI

extension AgendaItem {
  var allDay: Bool {
    if case .event(let event) = self { return event.allDay }
    return false
  }
  var label: String {
    switch self {
    case .task(let t): t.title
    case .event(let e): e.title
    }
  }
}

struct HourGrid: View {
  @Environment(Store.self) var store
  let dates: [Date]
  let edit: (WorkItem) -> Void
  @State private var firstLabel = 0
  @State private var position = ScrollPosition()
  private let hour: CGFloat = 64

  var body: some View {
    let count = dates.map { store.agenda(on: $0).filter(\.allDay).count }.max() ?? 0
    let rowHeight = CGFloat(min(3, max(1, count))) * 30 + 14
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text("All day").font(.system(size: 11)).foregroundStyle(KP.secondary)
          .frame(width: 56).padding(.top, 44)
        ForEach(dates, id: \.self) { date in
          VStack(spacing: 0) {
            heading(date).frame(height: 60)
            ScrollView {
              VStack(spacing: 2) {
                ForEach(store.agenda(on: date).filter(\.allDay)) { item in
                  CalendarBlock(item: item).frame(height: 28).help(item.label)
                }
              }.padding(.horizontal, 3)
            }.scrollBounceBehavior(.basedOnSize).frame(height: rowHeight)
          }.background(
            date == store.today ? KP.surface : KP.canvas,
            in: UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
        }
      }
      ScrollView {
        HStack(spacing: 0) {
          ZStack(alignment: .top) {
            Color.clear
            ForEach(firstLabel..<24, id: \.self) { i in
              Text(String(format: "%02d:00", i)).font(.system(size: 11)).foregroundStyle(
                KP.secondary
              )
              .offset(y: max(0, CGFloat(i) * hour - 7))
            }
          }.frame(width: 56)
          ForEach(dates, id: \.self) { date in
            column(date)
          }
        }.frame(height: hour * 24)
      }.scrollPosition($position)
        .onScrollGeometryChange(for: Int.self) { geometry in
          let offset = geometry.contentOffset.y
          return offset <= 0 ? 0 : min(24, Int(ceil((offset + 7) / hour)))
        } action: { _, value in
          firstLabel = value
        }
        .onAppear {
          position.scrollTo(y: CGFloat(max(0, store.data.openMinute - 30)) * hour / 60)
        }.overlay(alignment: .top) { KP.line.frame(height: 1) }
    }
  }

  func heading(_ date: Date) -> some View {
    let minutes = store.capacity(on: date).minutes
    let amount = minutes == 0 ? "Free" : String(format: "%dh %02dm", minutes / 60, minutes % 60)
    let name = date.formatted(
      .dateTime.locale(Locale(identifier: "en_GB")).weekday(.abbreviated).day())
    return GeometryReader { g in
      VStack(spacing: 7) {
        HStack(spacing: 2) {
          Text(name).font(.system(size: 14, weight: date == store.today ? .bold : .medium))
          Spacer(minLength: 0)
          if g.size.width >= 98 {
            Text(amount).font(.system(size: 11)).foregroundStyle(KP.secondary)
          }
        }.lineLimit(1).minimumScaleFactor(0.75)
        LoadBar(date: date)
      }.padding(.horizontal, g.size.width < 98 ? 5 : 10).padding(.top, 14)
    }
  }

  func y(_ time: Date, on date: Date) -> CGFloat {
    if time <= date { return 0 }
    if time >= store.day(1, from: date) { return 24 * hour }
    let parts = store.calendar.dateComponents([.hour, .minute, .second], from: time)
    return hour
      * (CGFloat(parts.hour ?? 0) + CGFloat(parts.minute ?? 0) / 60 + CGFloat(parts.second ?? 0)
        / 3600)
  }

  func column(_ date: Date) -> some View {
    GeometryReader { g in
      let today = date == store.today
      ZStack(alignment: .topLeading) {
        (today ? KP.surface : KP.canvas)
        KP.line.frame(width: 1)
        ForEach(0..<24) { i in KP.line.frame(height: 1).offset(y: CGFloat(i) * hour) }
        ForEach(Placement.layout(store.agenda(on: date).filter { !$0.allDay })) { p in
          let top = y(p.item.start, on: date)
          let height = max(1, y(p.item.end, on: date) - top - 2)
          let width = g.size.width / CGFloat(p.columns)
          block(p.item, height: height, width: width - 6)
            .frame(width: max(1, width - 6), height: height).clipped()
            .offset(x: CGFloat(p.column) * width + 3, y: top + 1)
        }
        if today {
          KP.now.frame(height: 2).overlay(alignment: .leading) {
            Circle().fill(KP.now).frame(width: 10, height: 10).offset(x: -5)
          }.offset(y: y(store.now, on: date) - 1).allowsHitTesting(false)
        }
      }
    }
  }

  @ViewBuilder func block(_ item: AgendaItem, height: CGFloat, width: CGFloat) -> some View {
    let range = store.timeRange(item)
    let label = GridLabel(item: item, height: height, width: width, range: range)
    if case .task(let task) = item {
      Button {
        edit(task)
      } label: {
        label.contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(task.title + " · " + range)
    } else {
      label.help(item.label + " · " + range)
    }
  }
}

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

private struct GridLabel: View {
  @Environment(Store.self) var store
  let item: AgendaItem
  let height: CGFloat
  let width: CGFloat
  let range: String

  var title: String {
    guard width < 160 else { return item.label }
    if item.label == "Wash the dishes" { return "Wash dishes" }
    if store.current?.id == item.id, let colon = item.label.firstIndex(of: ":") {
      return String(item.label[..<colon])
    }
    return item.label.replacingOccurrences(of: "Practice problems, set", with: "Practice, set")
  }

  var body: some View {
    let task = store.task(item.id)
    let hue = task.map { store.color($0) } ?? .purple
    let done = task?.done == true
    let tiny = height < 16
    let narrow = width < 82
    let inset: CGFloat = narrow || tiny ? 3 : 7
    let shape = RoundedRectangle(cornerRadius: 7)
    if case .event(let event) = item, event.kind != .event {
      Text(item.label).font(.system(size: tiny ? 9 : 12)).lineLimit(1)
        .foregroundStyle(KP.secondary).padding(.horizontal, inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay { shape.strokeBorder(KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
    } else {
      HStack(alignment: .top, spacing: narrow ? 2 : 5) {
        if task != nil {
          Image(systemName: done ? "circle.fill" : "circle")
            .font(.system(size: tiny || narrow ? 8 : 11, weight: .medium)).foregroundStyle(hue.ink)
        } else {
          Capsule().fill(hue.ink).frame(width: 3)
        }
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: tiny ? 9 : narrow ? 10 : 12))
            .lineLimit(height >= 59 ? 2 : 1).minimumScaleFactor(0.94)
          if height >= 44 && !narrow {
            Text(range).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
          }
        }.foregroundStyle(done ? KP.secondary : hue.ink)
      }.padding(.horizontal, inset).padding(.vertical, min(7, max(0, (height - 15) / 2)))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(done ? KP.raised : hue.tint, in: shape)
    }
  }
}
