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

/// An event without a time, above the hours.
private struct AllDayLabel: View {
  @Environment(Store.self) var store
  let event: Appointment

  var body: some View {
    let hue = store.color(event)
    let label = AgendaItem.event(event).label
    // Time for travel and rest is only outlined.
    let isBuffer = event.kind != .event
    HStack(alignment: .top, spacing: 5) {
      if !isBuffer { Capsule().fill(hue.ink).frame(width: 3) }
      Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
    }.padding(.horizontal, 7).padding(.vertical, 6.5)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .foregroundStyle(isBuffer ? KP.secondary : hue.ink)
      .background(isBuffer ? .clear : hue.tint, in: RoundedRectangle(cornerRadius: 7))
      .overlay {
        if isBuffer {
          RoundedRectangle(cornerRadius: 7).strokeBorder(
            KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
      }.clipped().frame(height: 28).help(label)
  }
}

private struct DayHeading: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let date: Date
  let rowHeight: CGFloat

  var body: some View {
    VStack(spacing: 0) {
      heading.frame(height: 60)
      ScrollView {
        VStack(spacing: 2) {
          ForEach(store.agenda(on: date).filter(\.allDay)) { item in
            if case .event(let event) = item {
              if store.canEdit(event) {
                let place = TaskEditor.Anchor.block(event.id, date)
                Button {
                  editor.open(EventDraft(event), at: place, in: store)
                } label: {
                  AllDayLabel(event: event).contentShape(Rectangle())
                }.buttonStyle(.plain).taskPopover(place)
              } else {
                EventButton(event: event) { AllDayLabel(event: event) }
              }
            }
          }
        }.padding(.horizontal, 3)
      }.scrollBounceBehavior(.basedOnSize).frame(height: rowHeight)
    }.background(
      date == store.today ? KP.surface : KP.canvas,
      in: UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
  }
  private var heading: some View {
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
}

private struct EventButton<Label: View>: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let event: Appointment
  @ViewBuilder let label: Label
  @State private var open = false
  var body: some View {
    Button {
      editor.deselect()
      open = true
    } label: {
      label.contentShape(Rectangle())
    }.buttonStyle(.plain).popover(
      isPresented: Binding(
        get: { open },
        set: {
          open = $0
          if !$0 { editor.noteClosed() }
        }), arrowEdge: .trailing
    ) {
      EventPopover(event: event).environment(store)
    }
  }
}

/// Turns a press or drag in a day column into a time range on quarter hours.
struct SlotSelection: Equatable {
  let start: Int
  let length: Int
  init(from: CGFloat, to: CGFloat, hour: CGFloat) {
    func minute(_ y: CGFloat) -> Double { min(1440, max(0, Double(y / hour) * 60)) }
    let (a, b) = (minute(min(from, to)), minute(max(from, to)))
    if abs(to - from) < 5 {
      // A plain click gets one hour, starting at the half hour that was clicked.
      start = min(1380, Int(minute(from) / 30) * 30)
      length = 60
    } else {
      start = min(1425, Int(a / 15) * 15)
      length = max(15, min(1440, Int((b / 15).rounded(.up)) * 15) - start)
    }
  }
}

private struct DayColumn: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  @Environment(BlockDrag.self) var drag
  let date: Date
  /// Number of visible days, the limit for dragging sideways.
  let days: Int
  /// Only read when a task is pressed, so scrolling does not redraw the column.
  let strip: StripScroll
  @State private var selection: SlotSelection?
  @State private var ignoring = false
  private var hour: CGFloat { HourGrid.hour }

  var body: some View {
    GeometryReader { g in
      let today = date == store.today
      ZStack(alignment: .topLeading) {
        (today ? KP.surface : KP.canvas).contentShape(Rectangle()).gesture(create)
        Group {
          KP.line.frame(width: 1)
          ForEach(0..<24) { i in KP.line.frame(height: 1).offset(y: CGFloat(i) * hour) }
        }.allowsHitTesting(false)
        let items = store.agenda(on: date).filter { !$0.allDay }
        // Time set aside lies behind what is planned in it.
        let reserved = items.filter(\.isBlock)
        ForEach(Placement.layout(reserved)) { place($0, inset: 0, in: g.size.width) }
        ForEach(Placement.layout(items.filter { !$0.isBlock })) { p in
          let covered = reserved.contains { $0.start < p.item.end && $0.end > p.item.start }
          place(p, inset: covered ? 9 : 0, in: g.size.width)
        }
        ghost(g.size.width - 6, column: g.size.width)
        if let preview = drag.preview, let (title, hue) = look(preview.task),
          preview.start < store.day(1, from: date), preview.end > date
        {
          shape(
            title, from: preview.start, to: preview.end, hue: hue,
            width: g.size.width - 6
          ).shadow(color: .black.opacity(0.5), radius: 8, y: 3).allowsHitTesting(false)
        }
        if today {
          KP.now.frame(height: 2).overlay(alignment: .leading) {
            Circle().fill(KP.now).frame(width: 10, height: 10).offset(x: -5)
          }.offset(y: y(store.minute) - 1).allowsHitTesting(false)
        }
      }
    }
  }

  /// Something on the calendar. The inset keeps the time block behind it in reach.
  private func place(_ p: Placement, inset: CGFloat, in column: CGFloat) -> some View {
    let top = y(p.item.start)
    let height = max(1, y(p.item.end) - top - 2)
    let width = (column - inset) / CGFloat(p.columns)
    let left = inset + CGFloat(p.column) * width + 3
    return block(
      p.item, left: left, top: top, height: height, width: width - 6, column: column
    )
    .frame(width: max(1, width - 6), height: height).offset(x: left, y: top + 1)
  }

  private var create: some Gesture {
    DragGesture(minimumDistance: 0).onChanged { value in
      if selection == nil && !ignoring {
        editor.deselect()
        ignoring = editor.justClosed || editor.isOpen
      }
      guard !ignoring else { return }
      let next = SlotSelection(from: value.startLocation.y, to: value.location.y, hour: hour)
      if selection != nil, selection != next { Feedback.snap() }
      selection = next
    }.onEnded { _ in
      defer {
        selection = nil
        ignoring = false
      }
      guard let selection else { return }
      var draft = TaskDraft(start: time(selection.start))
      draft.length = selection.length
      draft.estimate = String(selection.length)
      draft.scheduled = true
      editor.open(draft, at: .slot(date), in: store)
    }
  }
  private func time(_ minute: Int) -> Date {
    store.calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: date)
      ?? date
  }

  /// Shows the range while dragging, then the unsaved task while its popover is open.
  @ViewBuilder private func ghost(_ width: CGFloat, column: CGFloat) -> some View {
    if editor.anchor == .slot(date),
      let draft = editor.draft.map({ ($0.start, $0.length) })
        ?? editor.event.map({ ($0.start, $0.length) })
    {
      // The popover has its own fixed spot, so it stays open when the task gets another day or
      // loses its time.
      let parts = store.calendar.dateComponents([.hour, .minute], from: draft.0)
      let top = hour * (CGFloat(parts.hour ?? 0) + CGFloat(parts.minute ?? 0) / 60)
      Color.clear.frame(
        width: max(1, width),
        height: max(14, min(CGFloat(draft.1) / 60 * hour, 24 * hour - top))
      )
      .allowsHitTesting(false).taskPopover(.slot(date)).offset(x: 3, y: top)
    }
    if let selection {
      shape(
        "New task", from: time(selection.start),
        to: time(selection.start).addingTimeInterval(Double(selection.length) * 60), hue: Hue.blue.tone,
        width: width)
    } else if let draft = newEntry, store.calendar.isDate(draft.start, inSameDayAs: date) {
      let top = y(draft.start)
      let height = max(14, y(draft.end) - top - 2)
      let item = WorkItem(
        id: BlockDrag.newTask, title: draft.title, start: draft.start, duration: draft.length,
        touched: draft.start)
      shape(
        draft.title, from: draft.start, to: draft.end, hue: draft.hue, width: width
      )
      .opacity(drag.preview?.task == BlockDrag.newTask ? 0.35 : 1)
      .overlay {
        handles(
          item, active: true, top: top, height: height, column: column,
          press: {
            guard editor.isOpen else { return false }
            (drag.draft, drag.event) = (editor.draft, editor.event)
            editor.close(in: store, save: false)
            return true
          }, drop: dropNew
        ).offset(x: 3, y: top + 1)
      }
    }
  }
  private struct Entry {
    let title: String, start: Date, length: Int, hue: Tone
    var end: Date { start.addingTimeInterval(Double(length) * 60) }
  }
  /// The unsaved task or event on the calendar, also while it is dragged and its popover is closed.
  private var newEntry: Entry? {
    var isNew = false
    if case .slot = editor.anchor { isNew = true }
    if let draft = drag.draft ?? (isNew ? editor.draft : nil), draft.scheduled {
      return Entry(
        title: draft.name.isEmpty ? "New task" : draft.name, start: draft.start,
        length: draft.length, hue: store.color(draft))
    }
    if let event = drag.event ?? (isNew ? editor.event : nil), !event.allDay {
      return Entry(
        title: event.name.isEmpty ? "New event" : event.name, start: event.start,
        length: event.length,
        hue: store.source(event.calendarID).map(store.tone) ?? Hue.purple.tone)
    }
    return nil
  }
  /// Title and color of the task in a preview.
  private func look(_ id: UUID) -> (String, Tone)? {
    if id == BlockDrag.newTask { return newEntry.map { ($0.title, $0.hue) } }
    if let event = store.event(id) { return (event.title, store.color(event)) }
    if let item = drag.planned { return store.look(item) }
    if let block = store.block(id) { return (store.data.name(of: block), store.color(block)) }
    return store.task(id).map { ($0.title, store.color($0)) }
  }
  private func shape(_ title: String, from: Date, to: Date, hue: Tone, width: CGFloat) -> some View {
    let top = y(from)
    let height = max(14, y(to) - top - 2)
    return VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
      if height >= 36 { Text(KP.time(from) + "–" + KP.time(to)).font(.system(size: 11)) }
    }.foregroundStyle(hue.ink).padding(.horizontal, 7).padding(.vertical, height < 28 ? 0 : 6)
      .frame(width: max(1, width), height: height, alignment: .topLeading)
      .background(hue.tint, in: RoundedRectangle(cornerRadius: 7))
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(hue.ink, lineWidth: 1.5) }
      .offset(x: 3, y: top + 1)
  }

  private func y(_ time: Date) -> CGFloat {
    if time <= date { return 0 }
    if time >= store.day(1, from: date) { return 24 * hour }
    let parts = store.calendar.dateComponents([.hour, .minute, .second], from: time)
    return hour
      * (CGFloat(parts.hour ?? 0) + CGFloat(parts.minute ?? 0) / 60 + CGFloat(parts.second ?? 0)
        / 3600)
  }

  @ViewBuilder private func block(
    _ item: AgendaItem, left: CGFloat, top: CGFloat, height: CGFloat, width: CGFloat,
    column: CGFloat
  ) -> some View {
    let range = store.timeRange(item)
    let label = GridLabel(item: item, height: height, width: width, range: range)
      .frame(width: max(1, width), height: height).clipped().contentShape(Rectangle())
    switch item {
    case .task(let task) where store.data.archive.contains(task):
      // Only shows what was done. Changing it takes bringing its project or group back.
      Button {
        editor.close(in: store)
        if let project = task.projectID { store.screen = .project(project) }
      } label: {
        label
      }.buttonStyle(.plain).help(task.title + " · " + range + " · Archived")
    case .task(let task):
      let place = TaskEditor.Anchor.block(task.id, date)
      let open = { editor.open(TaskDraft(task, store: store), at: place, in: store) }
      let mark = MarkLayout(width: width, height: height).target.offsetBy(dx: left, dy: top + 1)
      let toggle = {
        editor.close(in: store)
        store.toggleDone(task)
      }
      let selected = editor.selected == task.id
      label.overlay {
        if selected {
          RoundedRectangle(cornerRadius: 7).strokeBorder(store.color(task).ink, lineWidth: 1.5)
        }
      }
      .opacity(drag.preview?.task == task.id ? 0.35 : 1)
      .overlay {
        handles(
          task, active: selected, top: top, height: height, column: column,
          press: {
            drag.followed = editor.draft != nil
            editor.close(in: store)
            return drag.followed
          }, drop: { drop(task, at: $0) })
      }
      .gesture(
        change(task, top: top, height: height, column: column) { point in
          // The place inside the day, also when the days were still gliding under the pointer.
          let place = Double(point.x / column) + drag.pressedDays
          let x = CGFloat(place - floor(place)) * column
          if mark.contains(CGPoint(x: x, y: point.y)) { toggle() } else { open() }
        }
      )
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, open)
      .accessibilityAction(named: store.ticked(task) ? "Reopen" : "Complete", toggle)
      .help(task.title + " · " + range).taskPopover(place)
    case .event(let event):
      if store.canEdit(event) {
        let place = TaskEditor.Anchor.block(event.id, date)
        let stand = WorkItem(
          id: event.id, title: event.title, start: event.start, duration: event.duration,
          touched: event.start)
        let selected = editor.selected == event.id
        let open = { editor.open(EventDraft(event), at: place, in: store) }
        label.overlay {
          if selected {
            RoundedRectangle(cornerRadius: 7)
              .strokeBorder(store.color(event).ink, lineWidth: 1.5)
          }
        }
        .opacity(drag.preview?.task == event.id ? 0.35 : event.isFree ? 0.6 : 1)
        .overlay {
          handles(
            stand, active: selected, top: top, height: height, column: column,
            press: {
              drag.followed = editor.event != nil
              editor.close(in: store)
              return drag.followed
            }, drop: { drop(stand, at: $0) })
        }
        .gesture(change(stand, top: top, height: height, column: column) { _ in open() })
        .contextMenu {
          Button("Delete", role: .destructive) {
            editor.close(in: store, save: false)
            store.delete(event)
          }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .help(item.label + " · " + range).taskPopover(place)
      } else {
        EventButton(event: event) { label }.opacity(event.isFree ? 0.6 : 1)
          .help(item.label + " · " + range)
      }
    case .block(let block, let name):
      // Moves and resizes like a task.
      let stand = WorkItem(
        id: block.id, title: name, projectID: block.projectID, start: block.start,
        duration: block.duration, touched: block.start)
      let selected = editor.selected == block.id
      let open = { editor.showBlock(block.id, on: date, in: store) }
      BlockLabel(
        name: name, range: range, hue: store.color(block), selected: selected, height: height
      )
      .frame(width: max(1, width), height: height).contentShape(Rectangle())
      .opacity(drag.preview?.task == block.id ? 0.35 : 1)
      .overlay {
        handles(
          stand, active: selected, top: top, height: height, column: column,
          press: {
            drag.followed = editor.openBlock != nil
            editor.close(in: store)
            return drag.followed
          }, drop: { drop(stand, at: $0) })
      }
      .gesture(change(stand, top: top, height: height, column: column) { _ in open() })
      .contextMenu {
        Button("Delete", role: .destructive) {
          editor.close(in: store)
          store.deleteBlock(block.id)
        }
      }
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityLabel("Time for " + name + ", " + range)
      .accessibilityAction(.default, open)
      .help("Time for " + name + " · " + range).blockPopover(block.id, on: date)
    }
  }

  /// Makes the edges of a task resize it, also while its popover is open.
  @ViewBuilder private func handles(
    _ task: WorkItem, active: Bool, top: CGFloat, height: CGFloat, column: CGFloat,
    press: @escaping () -> Bool, drop: @escaping (BlockDrag.Preview?) -> Void
  ) -> some View {
    #if os(macOS)
      let edge = edge(height)
      let (ownsTop, ownsBottom) = ownEdges(task)
      GeometryReader { g in
        ResizeArea(
          active: active, edge: edge, top: ownsTop, bottom: ownsBottom, dismiss: press
        ) { from, to, ended in
          let origin = g.frame(in: .named(HourGrid.space)).origin
          func place(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + origin.x, y: p.y + origin.y) }
          let next = preview(
            task, from: place(from), to: place(to), top: top, height: height, column: column)
          if ended {
            drop(next)
          } else if drag.preview != nil || hypot(to.x - from.x, to.y - from.y) >= 4 {
            show(next)
          }
        }
      }.allowsHitTesting(false)
        .overlay(alignment: .top) { grip(edge, shown: active && ownsTop, .top) }
        .overlay(alignment: .bottom) { grip(edge, shown: active && ownsBottom, .bottom) }
    #endif
  }
  private func edge(_ height: CGFloat) -> CGFloat { min(7, height / 4) }
  /// Whether the top and bottom edge in this day belong to the task, and not to midnight.
  private func ownEdges(_ task: WorkItem) -> (top: Bool, bottom: Bool) {
    let start = task.start ?? date
    let end = start.addingTimeInterval(Double(task.minutes) * 60)
    return (start >= date, end <= store.day(1, from: date))
  }

  #if os(macOS)
    /// Asks SwiftUI for the same pointer that `ResizeArea` sets, so the two never disagree.
    @ViewBuilder private func grip(
      _ height: CGFloat, shown: Bool, _ position: FrameResizePosition
    ) -> some View {
      if shown {
        Color.clear.frame(height: height).contentShape(Rectangle())
          .pointerStyle(.frameResize(position: position))
      }
    }
  #endif

  private func change(
    _ task: WorkItem, top: CGFloat, height: CGFloat, column: CGFloat,
    click: @escaping (CGPoint) -> Void
  ) -> some Gesture {
    func next(_ value: DragGesture.Value) -> BlockDrag.Preview? {
      preview(
        task, from: value.startLocation, to: value.location, top: top, height: height,
        column: column)
    }
    var followed: Bool { drag.followed && editor.selected == task.id }
    return DragGesture(minimumDistance: 0, coordinateSpace: .named(HourGrid.space))
      .onChanged { value in
        if value.translation == .zero { drag.pressedDays = strip.days }
        let distance = hypot(value.translation.width, value.translation.height)
        guard !followed, drag.preview != nil || distance >= 4 else { return }
        if drag.preview == nil {
          editor.close(in: store)
          if editor.selected != task.id { editor.deselect() }
        }
        show(next(value))
      }.onEnded { value in
        guard !followed else { return }
        guard drag.preview != nil else { return click(value.startLocation) }
        drop(task, at: next(value))
      }
  }
  /// The new time for a drag between two points of the strip.
  private func preview(
    _ task: WorkItem, from: CGPoint, to: CGPoint, top: CGFloat, height: CGFloat,
    column: CGFloat
  ) -> BlockDrag.Preview? {
    let (owns, edge) = (ownEdges(task), edge(height))
    // Only the selected or new task can be resized. Any other one moves, wherever it is grabbed.
    let mode: BlockDrag.Mode =
      editor.selected != task.id && task.id != BlockDrag.newTask
      ? .move
      : from.y - top < edge && owns.top
        ? .top : top + height - from.y < edge && owns.bottom ? .bottom : .move
    func slot(_ x: CGFloat) -> Int { min(days - 1, max(0, Int(floor(x / column)))) }
    let y = min(24 * hour, max(0, to.y))
    return BlockDrag.result(
      of: task, mode: mode, days: mode == .move ? slot(to.x) - slot(from.x) : 0,
      minutes: Double((y - from.y) / hour * 60), calendar: store.calendar)
  }
  private func show(_ next: BlockDrag.Preview?) {
    guard drag.preview != next else { return }
    if drag.preview != nil { Feedback.snap() }
    drag.preview = next
  }
  private func drop(_ task: WorkItem, at result: BlockDrag.Preview?) {
    guard drag.preview != nil else { return }
    drag.preview = nil
    if let result, let block = store.block(task.id) {
      return store.updateBlock(
        block.id, as: result.length == block.duration ? "Move" : "Resize"
      ) {
        $0.start = result.start
        $0.duration = result.length
      }
    }
    if let result, let event = store.event(task.id) {
      let moved = store.move(event, to: result.start, length: result.length)
      if editor.selected == event.id, let moved { editor.select(moved.id) }
      return
    }
    // The task may have been edited or synced while it was being dragged.
    guard let result, let latest = store.task(task.id) else { return }
    var draft = TaskDraft(latest, store: store)
    draft.start = result.start
    draft.length = result.length
    draft.save(in: store, as: result.length == latest.minutes ? "Move" : "Resize")
  }
  /// Goes on editing the new task at its new time. A click without a drag finishes it.
  private func dropNew(at result: BlockDrag.Preview?) {
    if var event = drag.event {
      let moved = drag.preview != nil
      (drag.event, drag.preview) = (nil, nil)
      guard moved else {
        if let saved = store.save(event) { editor.select(saved.id) }
        return
      }
      if let result { (event.start, event.length) = (result.start, result.length) }
      return editor.open(event, at: .slot(store.day(0, from: event.start)), in: store)
    }
    guard var draft = drag.draft else { return }
    let moved = drag.preview != nil
    (drag.draft, drag.preview) = (nil, nil)
    guard moved else { return editor.create(draft, in: store) }
    if let result {
      draft.start = result.start
      draft.length = result.length
    }
    editor.open(draft, at: .slot(store.day(0, from: draft.start)), in: store)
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

/// Where the circle of a task sits in its block, for drawing it and for clicks on it.
private struct MarkLayout {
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
private struct BlockLabel: View {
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

private struct GridLabel: View {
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
