import SwiftUI

struct PhoneOverview: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  /// Nil follows today.
  @State private var picked: Date?
  private var date: Date { picked ?? store.today }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          WeekStrip(selection: date) { picked = $0 == store.today ? nil : $0 }
          VStack(alignment: .leading, spacing: 16) {
            CapacityView(date: date)
            if date == store.today { chips }
            allDay
            DayTimeline(date: date).id(date)
          }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 24)
        }
      }.background(KP.canvas).screenTitle("Overview").toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("New task", systemImage: "plus") { router.sheet = .new(NewTask(start: newStart)) }
            .tint(.white)
        }
      }
    }
  }
  /// On another day, a new task belongs there.
  private var newStart: Date? {
    guard date != store.today else { return nil }
    return store.freeSlot(WorkItem.defaultEstimate, on: date)
  }

  /// What can be done at any time today, then what needs attention.
  @ViewBuilder private var chips: some View {
    let anytime = store.anytime.filter { $0.deadline != nil }
    let ids = Set(anytime.map(\.id))
    let all = anytime + store.attention.filter { !ids.contains($0.id) }
    if !all.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(all) { TaskChip(task: $0) }
        }.scrollTargetLayout()
      }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned).scrollClipDisabled()
    }
  }
  @ViewBuilder private var allDay: some View {
    ForEach(store.agenda(on: date)) { item in
      if case .event(let event) = item, event.allDay {
        let hue = store.color(event)
        Button(event.title) { router.sheet = .event(event) }.buttonStyle(.plain)
          .font(.system(size: 14)).foregroundStyle(hue.ink).lineLimit(1)
          .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
          .background(hue.tint, in: RoundedRectangle(cornerRadius: 8))
      }
    }
  }
}

private struct TaskChip: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let task: WorkItem
  var body: some View {
    let hue = store.color(task)
    HStack(spacing: 0) {
      Button {
        store.toggleDone(task)
      } label: {
        DoneMark(done: store.ticked(task), color: hue.ink, size: 14).frame(width: 30, height: 36)
      }.buttonStyle(PressStyle()).accessibilityLabel("Complete " + task.title)
      Button {
        router.sheet = .task(task)
      } label: {
        HStack(spacing: 4) {
          Text(task.title).lineLimit(1)
          if store.overdue(task) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(KP.urgent)
              .accessibilityLabel("Overdue")
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }.buttonStyle(.plain)
    }.font(.system(size: 14)).foregroundStyle(hue.ink).padding(.trailing, 8).frame(height: 32)
      .background(hue.tint, in: RoundedRectangle(cornerRadius: 8))
      .containerRelativeFrame(.horizontal, count: 2, spacing: 8)
      .contextMenu { TaskMenu(task: task) }
  }
}

/// One week of days with how full they are. Swiping shows other weeks.
struct WeekStrip: View {
  private static let weeks = -52...52
  @Environment(Store.self) private var store
  let selection: Date
  let pick: (Date) -> Void
  @State private var week: Int? = 0

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        ForEach(Self.weeks, id: \.self) { week in
          HStack(spacing: 6) {
            ForEach(days(week), id: \.self) { day($0) }
          }.padding(.horizontal, 16).containerRelativeFrame(.horizontal)
        }
      }.scrollTargetLayout()
    }.scrollTargetBehavior(.paging).scrollIndicators(.hidden).scrollPosition(id: $week)
      .frame(height: 68).padding(.top, 8)
  }
  private func days(_ week: Int) -> [Date] {
    let weekday = store.calendar.component(.weekday, from: store.today)
    let back = (weekday - store.calendar.firstWeekday + 7) % 7
    return (0..<7).map { store.day($0 - back + week * 7) }
  }
  private func day(_ date: Date) -> some View {
    let load = store.capacity(on: date)
    let picked = date == selection
    let share = min(1, Double(load.minutes) / Double(max(1, load.limit)))
    return Button {
      pick(date)
    } label: {
      VStack(spacing: 3) {
        Text(date.formatted(.dateTime.weekday(.abbreviated))).font(.system(size: 13))
          .foregroundStyle(picked ? .white : KP.secondary)
        Text(date.formatted(.dateTime.day())).font(.system(size: 19, weight: .semibold))
          .foregroundStyle(date == store.today && !picked ? KP.focus : .white)
        Capsule().fill(KP.control).frame(width: 28, height: 4).overlay(alignment: .leading) {
          Capsule().fill(load.over ? KP.warning : KP.focus).frame(width: 28 * share)
        }
      }.frame(maxWidth: .infinity).frame(height: 66)
        .background(picked ? KP.control : .clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(
        date.formatted(.dateTime.weekday(.wide).day().month()) + ", "
          + KP.duration(load.minutes) + " planned")
      .accessibilityAddTraits(picked ? .isSelected : [])
  }
}

/// The day as a calendar. Tapping free time plans a new task there.
struct DayTimeline: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let date: Date
  @State private var showsEarlier = false
  private static let hour: CGFloat = 72
  private static let gutter: CGFloat = 52

  private var items: [AgendaItem] { store.agenda(on: date).filter { !$0.allDay } }
  private func minute(_ time: Date) -> Double {
    if time < date { return 0 }
    if time >= store.day(1, from: date) { return 1440 }
    let parts = store.calendar.dateComponents([.hour, .minute], from: time)
    return Double(parts.hour! * 60 + parts.minute!)
  }
  /// The first hour with something to show.
  private var fullStart: Int {
    Int(min(Double(store.data.openMinute), items.map { minute($0.start) }.min() ?? 1440) / 60)
  }
  /// Today begins with what is going on now.
  private var start: Int {
    guard date == store.today, !showsEarlier else { return fullStart }
    let running = items.filter { $0.start <= store.minute && $0.end > store.minute }
    let first = running.map { minute($0.start) }.min() ?? minute(store.minute)
    return max(fullStart, min(Int(first / 60), store.data.closeMinute / 60 - 1))
  }
  private var end: Int {
    let last = items.map { minute($0.end) }.max() ?? 0
    return min(24, Int(ceil(max(Double(store.data.closeMinute), last) / 60)))
  }

  var body: some View {
    let (start, end) = (start, max(end, start + 1))
    let items = items.filter { minute($0.end) > Double(start * 60) }
    VStack(alignment: .leading, spacing: 6) {
      if start > fullStart || showsEarlier {
        Button {
          withAnimation(KP.motion(.smooth)) { showsEarlier.toggle() }
        } label: {
          Label(
            showsEarlier ? "Hide earlier" : "Earlier today",
            systemImage: showsEarlier ? "chevron.down" : "chevron.up"
          ).font(.system(size: 13)).foregroundStyle(KP.secondary).frame(minHeight: 28)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      GeometryReader { geo in
        let width = geo.size.width - Self.gutter
        ZStack(alignment: .topLeading) {
          ForEach(start..<end, id: \.self) { hour in
            HStack(spacing: 0) {
              Text(String(format: "%02d:00", hour)).font(.system(size: 13))
                .foregroundStyle(KP.secondary).frame(width: Self.gutter, alignment: .leading)
                .opacity(hidesLabel(hour) ? 0 : 1)
              KP.line.frame(height: 1)
            }.frame(height: 16).offset(y: CGFloat(hour - start) * Self.hour - 8)
          }
          Color.clear.contentShape(Rectangle())
            .gesture(
              SpatialTapGesture().onEnded { tap in
                plan(at: Int(tap.location.y / Self.hour * 60) + start * 60)
              })
          // Time set aside lies behind what is planned in it.
          ForEach(items.filter(\.isBlock)) { item in
            TimelineItem(item: item, height: height(item, start))
              .frame(width: width, height: height(item, start))
              .offset(x: Self.gutter, y: top(item, start))
          }
          ForEach(Placement.layout(items.filter { !$0.isBlock })) { place in
            let column = (width + 4) / CGFloat(place.columns)
            TimelineItem(item: place.item, height: height(place.item, start))
              .frame(width: column - 4, height: height(place.item, start))
              .offset(
                x: Self.gutter + column * CGFloat(place.column), y: top(place.item, start))
          }
          if date == store.today { now(start, end) }
        }
      }.frame(height: CGFloat(end - start) * Self.hour).padding(.top, 8)
    }
  }
  private func top(_ item: AgendaItem, _ start: Int) -> CGFloat {
    max(0, CGFloat(minute(item.start) / 60 - Double(start)) * Self.hour) + 1
  }
  /// Something that began before the first hour only shows what is left of it.
  private func height(_ item: AgendaItem, _ start: Int) -> CGFloat {
    let from = max(minute(item.start), Double(start * 60))
    return max(22, CGFloat((minute(item.end) - from) / 60) * Self.hour - 2)
  }
  /// The time of day covers it.
  private func hidesLabel(_ hour: Int) -> Bool {
    date == store.today && abs(minute(store.minute) - Double(hour * 60)) < 14
  }
  @ViewBuilder private func now(_ start: Int, _ end: Int) -> some View {
    let minute = minute(store.minute) / 60
    if minute >= Double(start), minute < Double(end) {
      HStack(spacing: 6) {
        Text(KP.time(store.minute)).font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.black).padding(.horizontal, 6).frame(height: 18)
          .background(KP.now, in: Capsule())
        KP.now.frame(height: 2)
      }.frame(height: 18).offset(y: CGFloat(minute - Double(start)) * Self.hour - 9)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
  private func plan(at minute: Int) {
    let minute = min(1425, max(0, minute / 15 * 15))
    let time = store.calendar.date(
      bySettingHour: minute / 60, minute: minute % 60, second: 0, of: date)
    router.sheet = .new(NewTask(start: time))
  }
}

private struct TimelineItem: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let item: AgendaItem
  let height: CGFloat

  var body: some View {
    switch item {
    case .task(let task): taskView(task)
    case .event(let event):
      if event.kind == .event { eventView(event) } else { quiet(event) }
    case .block(let block, let name):
      let hue = store.color(block)
      Button {
        store.focus(on: block)
      } label: {
        VStack(alignment: .leading, spacing: 0) {
          Text("Time for " + name).font(.system(size: 14))
          Spacer(minLength: 0)
        }.foregroundStyle(hue.ink).padding(8).frame(maxWidth: .infinity, alignment: .leading)
          .background(hue.tint.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
          .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(
              hue.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          }
      }.buttonStyle(.plain)
    }
  }
  private var time: String { KP.time(item.start) + "–" + KP.time(item.end) }

  private func taskView(_ task: WorkItem) -> some View {
    let hue = store.color(task)
    let ticked = store.ticked(task)
    return HStack(alignment: .top, spacing: 0) {
      Button {
        store.toggleDone(task)
      } label: {
        DoneMark(done: ticked, color: hue.ink, size: 13)
          .frame(width: 27, height: min(height, 30)).contentShape(Rectangle())
      }.buttonStyle(PressStyle())
        .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title)
      label(task.title)
    }.foregroundStyle(ticked ? KP.secondary : hue.ink)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(ticked ? KP.raised : hue.tint, in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle()).onTapGesture { router.sheet = .task(task) }
      .contextMenu { TaskMenu(task: task) }
  }
  private func eventView(_ event: Appointment) -> some View {
    let hue = store.color(event)
    return Button {
      router.sheet = .event(event)
    } label: {
      HStack(alignment: .top, spacing: 6) {
        Capsule().fill(hue.ink).frame(width: 3).padding(.vertical, 5)
        label(event.title)
      }.padding(.leading, 8).foregroundStyle(hue.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(hue.tint, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private func label(_ title: String) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.system(size: 15)).lineLimit(height > 70 ? 2 : 1)
      if height >= 40 { Text(time).font(.system(size: 13)).lineLimit(1) }
    }.padding(.top, height < 30 ? 1 : 6).padding(.trailing, 6)
  }
  /// The way to an event, or a break.
  private func quiet(_ event: Appointment) -> some View {
    Button {
      router.sheet = .event(event)
    } label: {
      Text(event.title).font(.system(size: 13)).foregroundStyle(KP.secondary).lineLimit(1)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(KP.canvas, in: RoundedRectangle(cornerRadius: 8)).overlay {
          RoundedRectangle(cornerRadius: 8).strokeBorder(
            KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
