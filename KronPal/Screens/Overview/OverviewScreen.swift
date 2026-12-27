import SwiftUI

enum CalendarSpan: String, CaseIterable {
  case day = "Day"
  case week = "Week"
  case month = "Month"

  func dates(_ date: Date, calendar: Calendar) -> [Date] {
    let first =
      self == .month
      ? calendar.dateInterval(of: .month, for: date)!.start : calendar.startOfDay(for: date)
    let offset = self == .day ? 0 : (calendar.component(.weekday, from: first) + 5) % 7
    let count =
      self == .day
      ? 1
      : self == .week
        ? 7 : ((calendar.range(of: .day, in: .month, for: date)!.count + offset + 6) / 7) * 7
    return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0 - offset, to: first) }
  }
}

struct OverviewScreen: View {
  @Environment(Store.self) var store
  /// First visible day in Day and Week, any day of the month in Month.
  @State private var anchor: Date?
  @State private var span = CalendarSpan.week
  @State private var editor = TaskEditor()
  @Namespace private var picker
  private var first: Date { anchor ?? start(of: span, for: store.today) }
  /// The day that decides which month is named: the middle of a visible week.
  private var date: Date { span == .week ? store.day(3, from: first) : first }

  /// The selected task, as long as it is on screen.
  private var selected: WorkItem? {
    guard span != .month, !editor.isOpen, let task = store.task(editor.selected),
      !store.data.archive.contains(task), let start = task.start,
      isShown(start, start.addingTimeInterval(Double(task.minutes) * 60))
    else { return nil }
    return task
  }
  /// All-day events can be scrolled out of their rows, so only their popover deletes them.
  private var selectedEvent: Appointment? {
    guard span != .month, !editor.isOpen, let event = store.event(editor.selected),
      store.canEdit(event), !event.allDay, isShown(event.start, event.end)
    else { return nil }
    return event
  }
  private func isShown(_ start: Date, _ end: Date) -> Bool {
    let hours = editor.visibleHours
    return (0..<(span == .day ? 1 : 7)).contains {
      let day = store.day($0, from: first)
      return start < min(day.addingTimeInterval(hours.upperBound * 3600), store.day(1, from: day))
        && end > max(day.addingTimeInterval(hours.lowerBound * 3600), day)
    }
  }

  private func start(of span: CalendarSpan, for date: Date) -> Date {
    span == .month ? date : span.dates(date, calendar: store.calendar)[0]
  }

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 1050
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          toolbar(compact)
          if span == .month {
            MonthGrid(dates: span.dates(date, calendar: store.calendar), anchor: date) {
              anchor = $0
              span = .day
            }
          } else {
            HourGrid(
              first: Binding(get: { first }, set: { anchor = $0 }), count: span == .day ? 1 : 7
            ).id(span)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        TodayPanel().frame(width: compact ? 270 : 320)
      }
    }.environment(editor).finishes(editor, in: store)
      .deletesTask {
        if let task = selected {
          editor.delete(task, in: store)
        } else if let event = selectedEvent {
          editor.deselect()
          store.delete(event)
        }
      }
      .onAppear { editor.offersEvents = true }
      .task(id: store.revealed) {
        guard let block = store.block(store.revealed) else { return }
        if span == .month { span = .week }
        let day = store.day(0, from: block.start)
        let days = span == .day ? 1 : 7
        if day < first || day >= store.day(days, from: first) { anchor = start(of: span, for: day) }
        // The day has to be on screen before the popover can point to it.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        store.revealed = nil
        editor.showBlock(block.id, on: day, in: store)
      }
  }

  func show(_ new: CalendarSpan) {
    guard new != span else { return }
    let count = span == .week ? 7 : 1
    let visible = store.today >= first && store.today < store.day(count, from: first)
    let sameMonth = store.calendar.isDate(first, equalTo: store.today, toGranularity: .month)
    let focus = (span == .month ? sameMonth : visible) ? store.today : new == .month ? date : first
    anchor = start(of: new, for: focus)
    span = new
  }

  func step(_ delta: Int) {
    anchor = store.calendar.date(
      byAdding: span == .month ? .month : .day,
      value: delta * (span == .week ? 7 : 1), to: first)
  }

  func toolbar(_ compact: Bool) -> some View {
    HStack(spacing: compact ? 4 : 8) {
      Text(date.formatted(.dateTime.locale(Locale(identifier: "en_US")).month(.wide).year()))
        .font(.system(size: compact ? 21 : 28)).lineLimit(1).minimumScaleFactor(0.6)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        ForEach(CalendarSpan.allCases, id: \.self) { s in
          Button {
            show(s)
          } label: {
            Text(s.rawValue)
              .frame(width: compact ? 47 : 61, height: 26)
              .foregroundStyle(span == s ? .white : KP.secondary)
              .background {
                if span == s {
                  Capsule().fill(KP.control).matchedGeometryEffect(id: "span", in: picker)
                }
              }
              .contentShape(Capsule())
          }
        }
      }.animation(KP.motion(.snappy(duration: 0.25)), value: span)
        .padding(3).background(KP.raised, in: Capsule()).buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
      PillButton(title: "", icon: "chevron.left") { step(-1) }.help("Previous")
      PillButton(title: "Today") { anchor = start(of: span, for: store.today) }
      PillButton(title: "", icon: "chevron.right") { step(1) }.help("Next")
      PillButton(title: "New", icon: "plus", fill: KP.focus, ink: .black) {
        editor.open(TaskDraft(start: store.freeSlot(WorkItem.defaultEstimate)), at: .button, in: store)
      }.keyboardShortcut("n").taskPopover(.button, edge: .bottom)
    }.padding(.leading, compact ? 12 : 24).padding(.trailing, compact ? 8 : 16)
      .padding(.top, 8).frame(height: 68)
  }
}

struct LoadBar: View {
  @Environment(Store.self) var store
  let date: Date
  var body: some View {
    let c = store.capacity(on: date)
    Capsule().fill(KP.control).frame(height: 5).overlay(alignment: .leading) {
      GeometryReader { g in
        Capsule().fill(c.over ? KP.warning : KP.focus)
          .frame(width: g.size.width * min(1, CGFloat(c.minutes) / CGFloat(max(1, c.limit))))
          .animation(KP.motion(.smooth(duration: 0.4)), value: c.minutes)
      }
    }.help(KP.duration(c.minutes) + " planned")
  }
}

private struct MonthGrid: View {
  @Environment(Store.self) var store
  let dates: [Date]
  let anchor: Date
  let select: (Date) -> Void
  var body: some View {
    Grid(horizontalSpacing: 1, verticalSpacing: 1) {
      GridRow {
        ForEach(dates.prefix(7), id: \.self) { day in
          Text(day.formatted(.dateTime.weekday())).frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(KP.canvas)
        }
      }
      ForEach(0..<dates.count / 7, id: \.self) { row in
        GridRow {
          ForEach(dates[(row * 7)..<(row * 7 + 7)], id: \.self) { day in
            Button {
              select(day)
            } label: {
              GeometryReader { g in
                let items = store.agenda(on: day)
                let slots = max(1, Int((g.size.height - 44) / 17))
                VStack(alignment: .leading, spacing: 2) {
                  Text(day.formatted(.dateTime.day())).foregroundStyle(
                    day == store.today ? KP.focus : .white)
                  LoadBar(date: day).padding(.vertical, 3)
                  ForEach(items.prefix(items.count > slots ? slots - 1 : slots)) { item in
                    Text(item.label).foregroundStyle(store.color(item).ink).lineLimit(1)
                  }
                  if items.count > slots {
                    Text("+\(items.count-slots+1) more").foregroundStyle(KP.secondary)
                  }
                }.font(.system(size: 12)).padding(6)
              }.background(day == store.today ? KP.raised : KP.canvas)
            }.buttonStyle(.plain).opacity(
              store.calendar.isDate(day, equalTo: anchor, toGranularity: .month) ? 1 : 0.55)
          }
        }
      }
    }.background(KP.line)
  }
}
