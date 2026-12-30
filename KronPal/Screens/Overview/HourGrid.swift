import SwiftUI

extension AgendaItem {
  var allDay: Bool {
    if case .event(let event) = self { return event.allDay }
    return false
  }
  var isBlock: Bool { if case .block = self { true } else { false } }
  var label: String {
    switch self {
    case .task(let t): t.title
    case .event(let e): e.title
    case .block(_, let name): name
    }
  }
}

/// Day columns that scroll sideways through time and vertically through the day.
struct HourGrid: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  /// First visible day. Follows scrolling, and scrolls when changed from outside.
  @Binding var first: Date
  let count: Int
  @State private var base: Date
  @State private var strip = StripScroll()
  @State private var drag = BlockDrag()
  @State private var firstLabel = 0
  @State private var vertical = ScrollPosition()
  static let hour: CGFloat = 64
  static let space = "strip"

  init(first: Binding<Date>, count: Int) {
    _first = first
    self.count = count
    _base = State(initialValue: first.wrappedValue)
  }
  private func date(_ index: Int) -> Date { store.day(index, from: base) }
  private func index(_ date: Date) -> Int {
    store.calendar.dateComponents(
      [.day], from: store.day(0, from: base), to: store.day(0, from: date)
    ).day ?? 0
  }

  var body: some View {
    GeometryReader { g in
      let width = max(1, (g.size.width - 56) / CGFloat(count))
      let columns = Array(strip.lower...(strip.upper + count - 1))
      let most = columns.map { store.agenda(on: date($0)).filter(\.allDay).count }.max() ?? 0
      let rowHeight = CGFloat(min(3, max(1, most))) * 30 + 14
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          Text("All day").font(.system(size: 11)).foregroundStyle(KP.secondary)
            .frame(width: 56).padding(.top, 44)
          row(columns, width: width) { DayHeading(date: $0, rowHeight: rowHeight) }
        }.frame(height: 60 + rowHeight)
        ScrollView {
          HStack(spacing: 0) {
            gutter
            row(columns, width: width) { DayColumn(date: $0, days: count, strip: strip) }
              .coordinateSpace(.named(Self.space))
              .onDrop(
                of: PlanDrop.types,
                delegate: PlanDrop(store: store, drag: drag, time: { time(at: $0, width: width) }) {
                  dropped($0)
                })
          }.frame(height: Self.hour * 24)
        }.scrollPosition($vertical)
          .onScrollGeometryChange(for: Int.self) { geometry in
            let offset = geometry.contentOffset.y
            return offset <= 0 ? 0 : min(24, Int(ceil((offset + 7) / Self.hour)))
          } action: { _, value in
            firstLabel = value
          }
          .onScrollGeometryChange(for: ClosedRange<Double>.self) { geometry in
            let top = geometry.contentOffset.y / Self.hour
            return top...(top + max(0, geometry.containerSize.height / Self.hour))
          } action: { _, value in
            editor.visibleHours = value
          }
          .overlay(alignment: .top) { KP.line.frame(height: 1) }
      }
      #if os(macOS)
        .background { ScrollCatcher(strip: strip) }
      #endif
      .onChange(of: width, initial: true) { strip.width = width }
    }
    .environment(drag)
    .onAppear {
      strip.count = count
      strip.onBegin = {
        editor.close(in: store)
        if let draft = drag.draft {
          (drag.draft, drag.preview) = (nil, nil)
          editor.create(draft, in: store)
        }
        if let event = drag.event {
          (drag.event, drag.preview) = (nil, nil)
          store.save(event)
        }
      }
      strip.onSettle = { day in
        let date = date(day)
        if date != first { first = date }
      }
      strip.jump(to: index(first))
      vertical.scrollTo(y: CGFloat(max(0, store.data.openMinute - 30)) * Self.hour / 60)
    }
    .onChange(of: first) {
      let day = index(first)
      guard Double(day) != strip.target ?? strip.days else { return }
      strip.glide(to: day, animated: abs(Double(day) - strip.days) <= 15)
    }
  }

  private func time(at point: CGPoint, width: CGFloat) -> Date? {
    guard point.x >= 0, point.x < width * CGFloat(count) else { return nil }
    let day = date(Int(floor(Double(point.x / width) + strip.days)))
    let minute = PlanDrop.minute(at: point.y, hour: Self.hour)
    return store.calendar.date(
      bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)
  }
  /// Selected right away, so that it can be resized. A new time block also shows its options.
  private func dropped(_ id: UUID) {
    editor.close(in: store)
    if let block = store.block(id) {
      editor.showBlock(id, on: store.day(0, from: block.start), in: store)
    } else {
      editor.select(id)
    }
  }

  private func row(
    _ columns: [Int], width: CGFloat, @ViewBuilder content: @escaping (Date) -> some View
  ) -> some View {
    Color.clear.overlay(alignment: .topLeading) {
      HStack(spacing: 0) {
        ForEach(columns, id: \.self) { content(date($0)).frame(width: width) }
      }.fixedSize(horizontal: true, vertical: false)
        .modifier(StripOffset(strip: strip, width: width))
    }.clipped().contentShape(Rectangle())
  }

  private var gutter: some View {
    ZStack(alignment: .top) {
      Color.clear
      ForEach(firstLabel..<24, id: \.self) { i in
        Text(String(format: "%02d:00", i)).font(.system(size: 11)).foregroundStyle(KP.secondary)
          .offset(y: max(0, CGFloat(i) * Self.hour - 7))
      }
    }.frame(width: 56)
  }
}

private struct StripOffset: ViewModifier {
  let strip: StripScroll
  let width: CGFloat
  func body(content: Content) -> some View {
    content.offset(x: CGFloat(Double(strip.lower) - strip.days) * width)
  }
}
