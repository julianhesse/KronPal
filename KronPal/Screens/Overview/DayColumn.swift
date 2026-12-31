import SwiftUI

/// Turns a press or drag in a day column into a time range on quarter hours.
struct SlotSelection: Equatable {
  let start: Int
  let length: Int
  private let click: Bool
  init(from: CGFloat, to: CGFloat, hour: CGFloat) {
    func minute(_ y: CGFloat) -> Double { min(1440, max(0, Double(y / hour) * 60)) }
    let (a, b) = (minute(min(from, to)), minute(max(from, to)))
    click = abs(to - from) < 5
    if click {
      // A plain click gets one hour, starting at the half hour that was clicked.
      start = min(1380, Int(minute(from) / 30) * 30)
      length = 60
    } else {
      start = min(1425, Int(a / 15) * 15)
      length = max(15, min(1440, Int((b / 15).rounded(.up)) * 15) - start)
    }
  }
  func span(on day: Date, calendar: Calendar) -> BlockDrag.Span? {
    guard let begin = BlockDrag.time(start, on: day, calendar: calendar),
      let end = BlockDrag.time(start + length, on: day, calendar: calendar)
    else { return nil }
    let elapsed = click ? length : max(15, Int(end.timeIntervalSince(begin) / 60))
    return BlockDrag.Span(id: BlockDrag.newTask, start: begin, length: elapsed)
  }
}

extension Store {
  /// The grid always shows 24 hours, even on days when the clocks change.
  func gridFrame(_ start: Date, _ end: Date, on day: Date) -> ClosedRange<CGFloat> {
    let top = gridHour(start, on: day) * HourGrid.hour + 1
    let bottom = gridHour(end, on: day) * HourGrid.hour - 1
    return top...max(top + 1, bottom)
  }
  func gridHour(_ time: Date, on date: Date) -> Double {
    if time <= date { return 0 }
    if time >= day(1, from: date) { return 24 }
    let parts = calendar.dateComponents([.hour, .minute, .second], from: time)
    return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600
  }
}

struct DayColumn: View {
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
        let front = Placement.layout(items.filter { !$0.isBlock }).map { p in
          // The inset keeps the time block behind it in reach.
          let covers = reserved.contains { $0.start < p.item.end && $0.end > p.item.start }
          return (item: p.item, spot: spot(p, inset: covers ? 9 : 0, in: g.size.width))
        }
        ForEach(Placement.layout(reserved)) {
          place($0.item, at: spot($0, inset: 0, in: g.size.width), behind: front.map(\.spot.frame))
        }
        ForEach(front, id: \.item.id) { place($0.item, at: $0.spot) }
        ghost(g.size.width - 6, column: g.size.width)
        if let preview = drag.preview, let (title, hue) = look(preview.id),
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

  /// Where a block is in this column.
  private struct Spot {
    let left: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat
    /// The width of a whole day.
    let column: CGFloat
    var frame: CGRect { CGRect(x: left, y: top + 1, width: max(1, width), height: height) }
  }
  private func spot(_ p: Placement, inset: CGFloat, in column: CGFloat) -> Spot {
    let frame = store.gridFrame(p.item.start, p.item.end, on: date)
    let top = frame.lowerBound - 1
    let height = frame.upperBound - frame.lowerBound
    let width = (column - inset) / CGFloat(p.columns)
    let left = inset + CGFloat(p.column) * width + 3
    return Spot(left: left, top: top, width: width - 6, height: height, column: column)
  }
  /// Something on the calendar, and what lies in front of it.
  private func place(_ item: AgendaItem, at spot: Spot, behind front: [CGRect] = []) -> some View {
    block(item, in: spot, behind: front)
      .frame(width: spot.frame.width, height: spot.height)
      .offset(x: spot.left, y: spot.frame.minY)
  }

  private var create: some Gesture {
    DragGesture(minimumDistance: 0).onChanged { value in
      if selection == nil && !ignoring {
        editor.deselect()
        ignoring = editor.justClosed || editor.hasPopover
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
      guard let span = selection?.span(on: date, calendar: store.calendar) else { return }
      var draft = TaskDraft(start: span.start)
      draft.length = span.length
      draft.estimate = String(span.length)
      draft.scheduled = true
      editor.open(draft, at: .slot(date), in: store)
    }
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
    if let span = selection?.span(on: date, calendar: store.calendar) {
      shape("New task", from: span.start, to: span.end, hue: Hue.blue.tone, width: width)
    } else if let draft = newEntry, store.calendar.isDate(draft.start, inSameDayAs: date) {
      let top = y(draft.start)
      let height = max(14, y(draft.end) - top - 2)
      let span = BlockDrag.Span(id: BlockDrag.newTask, start: draft.start, length: draft.length)
      let spot = Spot(left: 3, top: top, width: width, height: height, column: column)
      shape(
        draft.title, from: draft.start, to: draft.end, hue: draft.hue, width: width
      )
      .opacity(drag.preview?.id == span.id ? 0.35 : 1)
      .overlay {
        handles(
          span, active: true, in: spot,
          press: {
            guard editor.isOpen else { return false }
            (drag.draft, drag.event) = (editor.draft, editor.event)
            (drag.switched, drag.switchedEvent) = (editor.switched, editor.switchedEvent)
            editor.close(in: store, save: false)
            return true
          }, drop: dropNew
        ).offset(x: 3, y: top + 1)
      }
    }
  }
  private struct Entry {
    let title: String, start: Date, length: Int, hue: Tone
    var end: Date { start.adding(minutes: length) }
  }
  /// The unsaved task or event on the calendar, also while it is dragged and its popover is closed.
  private var newEntry: Entry? {
    var isNew = false
    if case .slot = editor.anchor { isNew = true }
    if let draft = drag.draft ?? (isNew ? editor.draft : nil), draft.scheduled {
      return Entry(
        title: draft.reserves
          ? reservedName(draft) : draft.name.isEmpty ? "New task" : draft.name, start: draft.start,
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
  private func reservedName(_ draft: TaskDraft) -> String {
    guard let project = draft.projectID else { return "Time for a project" }
    return store.data.name(
      of: TimeBlock(projectID: project, groupID: draft.groupID, start: draft.start))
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
    hour * store.gridHour(time, on: date)
  }

  @ViewBuilder private func block(
    _ item: AgendaItem, in spot: Spot, behind front: [CGRect]
  ) -> some View {
    let range = store.timeRange(item)
    let label = GridLabel(item: item, height: spot.height, width: spot.width, range: range)
      .frame(width: max(1, spot.width), height: spot.height).clipped().contentShape(Rectangle())
    let selected = editor.selected == item.id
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
      let mark = MarkLayout(width: spot.width, height: spot.height).target
        .offsetBy(dx: spot.left, dy: spot.top + 1)
      let toggle = {
        editor.close(in: store)
        store.toggleDone(task)
      }
      movable(
        label.selection(store.color(task), shown: selected),
        BlockDrag.Span(id: task.id, start: item.start, length: task.minutes), in: spot,
        isOpen: editor.draft != nil
      ) { point in
        // The place inside the day, also when the days were still gliding under the pointer.
        let place = Double(point.x / spot.column) + drag.pressedDays
        let x = CGFloat(place - floor(place)) * spot.column
        if mark.contains(CGPoint(x: x, y: point.y)) { toggle() } else { open() }
      }
      .opens(open)
      .accessibilityAction(named: store.ticked(task) ? "Reopen" : "Complete", toggle)
      .help(task.title + " · " + range).taskPopover(place)
    case .event(let event):
      if store.canEdit(event) {
        let place = TaskEditor.Anchor.block(event.id, date)
        let open = { editor.open(EventDraft(event), at: place, in: store) }
        movable(
          label.selection(store.color(event), shown: selected),
          BlockDrag.Span(id: event.id, start: event.start, length: event.duration), in: spot,
          opacity: event.isFree ? 0.6 : 1, isOpen: editor.event != nil
        ) { _ in open() }
        .contextMenu {
          Button("Delete", role: .destructive) {
            editor.close(in: store, save: false)
            store.delete(event)
          }
        }
        .opens(open)
        .help(item.label + " · " + range).taskPopover(place)
      } else {
        EventButton(event: event) { label }.opacity(event.isFree ? 0.6 : 1)
          .help(item.label + " · " + range)
      }
    case .block(let block, let name):
      let open = { editor.showBlock(block.id, on: date, in: store) }
      movable(
        BlockLabel(
          name: name, range: range, hue: store.color(block), selected: selected,
          height: spot.height
        )
        .frame(width: max(1, spot.width), height: spot.height).contentShape(Rectangle()),
        BlockDrag.Span(id: block.id, start: block.start, length: block.duration), in: spot,
        behind: front, isOpen: editor.openBlock != nil
      ) { _ in open() }
      .contextMenu {
        Button("Delete", role: .destructive) {
          editor.close(in: store)
          store.deleteBlock(block.id)
        }
      }
      .opens(open).accessibilityLabel("Time for " + name + ", " + range)
      .help("Time for " + name + " · " + range).blockPopover(block.id, on: date)
    }
  }

  /// Lets a block be moved, and resized once it is selected. `isOpen` tells whether its popover is.
  private func movable(
    _ label: some View, _ span: BlockDrag.Span, in spot: Spot, behind front: [CGRect] = [],
    opacity: Double = 1,
    isOpen: @autoclosure @escaping () -> Bool, click: @escaping (CGPoint) -> Void
  ) -> some View {
    label.opacity(drag.preview?.id == span.id ? 0.35 : opacity)
      .overlay {
        handles(
          span, active: editor.selected == span.id, in: spot, behind: front,
          press: {
            drag.followed = isOpen()
            editor.close(in: store)
            return drag.followed
          }, drop: { drop(span.id, at: $0) })
      }
      .gesture(change(span, in: spot, click: click))
  }
  /// Makes the edges of a block resize it, also while its popover is open.
  @ViewBuilder private func handles(
    _ span: BlockDrag.Span, active: Bool, in spot: Spot, behind front: [CGRect] = [],
    press: @escaping () -> Bool, drop: @escaping (BlockDrag.Span?) -> Void
  ) -> some View {
    #if os(macOS)
      let edge = edge(spot.height)
      let (ownsTop, ownsBottom) = ownEdges(span)
      GeometryReader { g in
        ResizeArea(
          active: active, edge: edge, top: ownsTop, bottom: ownsBottom,
          covered: front.map { $0.offsetBy(dx: -spot.frame.minX, dy: -spot.frame.minY) },
          dismiss: press
        ) { from, to, ended in
          let origin = g.frame(in: .named(HourGrid.space)).origin
          func place(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + origin.x, y: p.y + origin.y) }
          let next = preview(span, from: place(from), to: place(to), in: spot)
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
  /// Whether the top and bottom edge in this day belong to the block, and not to midnight.
  private func ownEdges(_ span: BlockDrag.Span) -> (top: Bool, bottom: Bool) {
    (span.start >= date, span.end <= store.day(1, from: date))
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
    _ span: BlockDrag.Span, in spot: Spot, click: @escaping (CGPoint) -> Void
  ) -> some Gesture {
    func next(_ value: DragGesture.Value) -> BlockDrag.Span? {
      preview(span, from: value.startLocation, to: value.location, in: spot)
    }
    var followed: Bool { drag.followed && editor.selected == span.id }
    return DragGesture(minimumDistance: 0, coordinateSpace: .named(HourGrid.space))
      .onChanged { value in
        if value.translation == .zero { drag.pressedDays = strip.days }
        let distance = hypot(value.translation.width, value.translation.height)
        guard !followed, drag.preview != nil || distance >= 4 else { return }
        if drag.preview == nil {
          editor.close(in: store)
          if editor.selected != span.id { editor.deselect() }
        }
        show(next(value))
      }.onEnded { value in
        guard !followed else { return }
        guard drag.preview != nil else { return click(value.startLocation) }
        drop(span.id, at: next(value))
      }
  }
  /// The new time for a drag between two points of the strip.
  private func preview(
    _ span: BlockDrag.Span, from: CGPoint, to: CGPoint, in spot: Spot
  ) -> BlockDrag.Span? {
    let (owns, edge) = (ownEdges(span), edge(spot.height))
    // Only the selected or new block can be resized. Any other one moves, wherever it is grabbed.
    let mode: BlockDrag.Mode =
      editor.selected != span.id && span.id != BlockDrag.newTask
      ? .move
      : from.y - spot.top < edge && owns.top
        ? .top : spot.top + spot.height - from.y < edge && owns.bottom ? .bottom : .move
    func slot(_ x: CGFloat) -> Int { min(days - 1, max(0, Int(floor(x / spot.column)))) }
    let y = min(24 * hour, max(0, to.y))
    return BlockDrag.result(
      of: span, mode: mode, days: mode == .move ? slot(to.x) - slot(from.x) : 0,
      minutes: Double((y - from.y) / hour * 60), calendar: store.calendar)
  }
  private func show(_ next: BlockDrag.Span?) {
    guard drag.preview != next else { return }
    if drag.preview != nil { Feedback.snap() }
    drag.preview = next
  }
  private func drop(_ id: UUID, at result: BlockDrag.Span?) {
    guard drag.preview != nil else { return }
    drag.preview = nil
    if let result, let block = store.block(id) {
      return store.updateBlock(
        block.id, as: result.length == block.duration ? "Move" : "Resize"
      ) {
        $0.start = result.start
        $0.duration = result.length
      }
    }
    if let result, let event = store.event(id) {
      let moved = store.move(event, to: result.start, length: result.length)
      if editor.selected == event.id, let moved { editor.select(moved.id) }
      return
    }
    // The task may have been edited or synced while it was being dragged.
    guard let result, let latest = store.task(id) else { return }
    var draft = TaskDraft(latest, store: store)
    draft.start = result.start
    draft.length = result.length
    draft.save(in: store, as: result.length == latest.minutes ? "Move" : "Resize")
  }
  /// Goes on editing the new task at its new time. A click without a drag finishes it.
  private func dropNew(at result: BlockDrag.Span?) {
    if var event = drag.event {
      let moved = drag.preview != nil
      (drag.event, drag.preview) = (nil, nil)
      guard moved else {
        if let saved = store.save(event) { editor.select(saved.id) }
        return
      }
      if let result { (event.start, event.length) = (result.start, result.length) }
      editor.open(
        event, at: .slot(store.day(0, from: event.start)), in: store, switchedFrom: drag.switched)
      return editor.presentLater()
    }
    guard var draft = drag.draft else { return }
    let moved = drag.preview != nil
    (drag.draft, drag.preview) = (nil, nil)
    guard moved else { return editor.create(draft, in: store) }
    if let result {
      draft.start = result.start
      draft.length = result.length
    }
    editor.open(
      draft, at: .slot(store.day(0, from: draft.start)), in: store,
      switchedFrom: drag.switchedEvent)
    editor.presentLater()
  }
}

extension View {
  fileprivate func selection(_ hue: @autoclosure () -> Tone, shown: Bool) -> some View {
    overlay {
      if shown { RoundedRectangle(cornerRadius: 7).strokeBorder(hue().ink, lineWidth: 1.5) }
    }
  }
  /// One button for VoiceOver.
  fileprivate func opens(_ open: @escaping () -> Void) -> some View {
    accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction(.default, open)
  }
}
