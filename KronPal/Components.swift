import SwiftUI

enum KP {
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
struct PillButton: View {
  var title: String
  var icon: String? = nil
  var fill: Color = KP.raised
  var ink: Color = .white
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon { Image(systemName: icon) }
        if !title.isEmpty { Text(title) }
      }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 14).frame(height: 32)
        .foregroundStyle(ink).background(fill, in: Capsule())
    }.buttonStyle(PressStyle())
  }
}
struct TaskRow: View {
  @Environment(Store.self) var store
  var task: WorkItem
  var subtitle: String? = nil
  var trailing: String? = nil
  var willToggle: () -> Void = {}
  /// Shows a button to focus on this task.
  var start: (() -> Void)?
  var body: some View {
    let hue = store.color(task)
    let count = store.stepCount(of: task)
    let habit = store.habit(task)
    let ticked = store.ticked(task)
    let steps = count.map { ", \($0.done) of \($0.total) subtasks done" } ?? ""
    HStack(spacing: 10) {
      Button {
        willToggle()
        store.toggleDone(task)
      } label: {
        DoneMark(done: ticked, color: hue.ink, part: count?.part)
      }.buttonStyle(PressStyle()).help((ticked ? "Reopen" : "Complete") + steps)
        .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title + steps)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          if task.important { ImportantMark() }
          Text(task.title).lineLimit(1).layoutPriority(1)
          TaskMarks(task: task)
        }
        if let subtitle {
          Text(subtitle).font(.system(size: 12)).foregroundStyle(
            store.overdue(task) ? KP.urgent : hue.ink
          ).lineLimit(1)
        }
      }
      Spacer(minLength: 2)
      if let habit { HealthBar(habit: habit).help(store.dueLabel(habit)) }
      Text(trailing ?? KP.duration(task.minutes)).lineLimit(1)
      if let start, !task.done {
        Button(action: start) {
          HStack(spacing: 5) {
            Image(systemName: "play.fill").font(.system(size: 9))
            Text("Start")
          }.font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 10).frame(height: 26).background(KP.focus, in: Capsule())
        }.buttonStyle(PressStyle()).help("Start this task now")
          .accessibilityLabel("Start " + task.title)
      }
    }.font(.system(size: 14)).padding(.horizontal, 11).frame(height: subtitle == nil ? 32 : 47)
      .foregroundStyle(task.done ? KP.secondary : hue.ink).background(
        task.done ? KP.surface : hue.tint, in: RoundedRectangle(cornerRadius: 10)
      ).animation(.easeOut(duration: 0.3), value: task.done)
  }
}
struct NoteRow: View {
  @Environment(Store.self) var store
  var note: Note
  @State private var hover = false
  /// The text being edited, nil while the note is only shown.
  @State private var draft: String?
  @FocusState private var writing: Bool
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Button(action: edit) {
        Image(systemName: "pencil").foregroundStyle(draft == nil ? KP.secondary : KP.focus)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).help("Edit note").accessibilityLabel("Edit note")
      if draft != nil {
        TextField(
          "Note", text: Binding(get: { draft ?? "" }, set: { if draft != nil { draft = $0 } }),
          axis: .vertical
        ).textFieldStyle(.plain).focused($writing).onAppear { writing = true }
          .onSubmit(save)
          .onChange(of: writing) { if !writing { save() } }
          #if os(macOS)
            .onExitCommand { draft = nil }
          #endif
      } else {
        LinkedText(note.text).fixedSize(horizontal: false, vertical: true)
          .onTapGesture(count: 2, perform: edit)
      }
      Spacer(minLength: 0)
      if hover && draft == nil {
        Button {
          delete()
        } label: {
          Image(systemName: "trash")
        }.buttonStyle(.plain).help("Delete note")
      }
    }.font(.system(size: 14)).padding(11).background(
      KP.raised, in: RoundedRectangle(cornerRadius: 10)
    ).overlay {
      if draft != nil { RoundedRectangle(cornerRadius: 10).strokeBorder(KP.focus) }
    }.onHover { hover = $0 }.contextMenu {
      Button("Edit", action: edit)
      Button("Delete") { delete() }
    }
  }
  private func delete() {
    withAnimation(KP.motion(.smooth(duration: 0.25))) { store.deleteNote(note) }
  }
  private func edit() { if draft == nil { draft = note.text } }
  /// Runs on Return and when the field loses focus. An emptied note keeps its old text.
  private func save() {
    guard let draft else { return }
    self.draft = nil
    store.editNote(note, draft)
  }
}
struct SegmentedBar: View {
  var count: Int
  var value: Double
  var color: Color = KP.focus
  var body: some View {
    HStack(spacing: 4) {
      ForEach(0..<max(1, count), id: \.self) { i in
        GeometryReader { g in
          RoundedRectangle(cornerRadius: 2).fill(KP.control).overlay(alignment: .leading) {
            Rectangle().fill(color).frame(width: g.size.width * min(1, max(0, value - Double(i))))
          }.clipShape(RoundedRectangle(cornerRadius: 2))
        }
      }
    }.frame(height: 10).animation(KP.motion(.smooth(duration: 0.5)), value: value)
  }
}
struct TimerControls: View {
  @Environment(Store.self) var store
  var body: some View {
    HStack(spacing: 16) {
      Button {
        store.adjust(-5)
      } label: {
        round(Text("-5m"))
      }.accessibilityLabel("Remove 5 minutes")
      Button {
        store.toggleTimer()
      } label: {
        Image(systemName: store.running ? "pause.fill" : "play.fill").font(.title2)
          .contentTransition(.symbolEffect(.replace))
          .animation(KP.motion(.snappy(duration: 0.25)), value: store.running)
          .foregroundStyle(.black).frame(width: 64, height: 64).background(KP.focus, in: Circle())
      }.accessibilityLabel(store.running ? "Pause" : "Resume")
      Button {
        store.adjust(5)
      } label: {
        round(Text("+5m"))
      }.accessibilityLabel("Add 5 minutes")
      Button {
        store.complete()
      } label: {
        round(Image(systemName: "checkmark"))
      }.help("Complete").accessibilityLabel("Complete task")
    }.buttonStyle(PressStyle()).font(.system(size: 14, weight: .medium))
      .disabled(store.current == nil)
  }
  private func round(_ label: some View) -> some View {
    label.frame(width: 48, height: 48).background(KP.raised, in: Circle()).contentShape(Circle())
  }
}
struct CapacityView: View {
  @Environment(Store.self) var store
  var date: Date
  var body: some View {
    let c = store.capacity(on: date)
    let total = store.data.closeMinute - store.data.openMinute
    let hours = max(1, Int(ceil(Double(total) / 60)))
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 2) {
        Text(KP.duration(c.minutes) + " planned")
        Spacer(minLength: 0)
        Text(
          c.over
            ? KP.duration(c.excess) + " into your buffer"
            : KP.duration(c.limit - c.minutes) + " still free"
        ).foregroundStyle(c.over ? KP.warning : KP.secondary)
      }.lineLimit(1).minimumScaleFactor(0.8)
      HStack(spacing: 4) {
        ForEach(0..<hours, id: \.self) { i in
          GeometryReader { g in
            let x = Double(i) / Double(hours)
            let width = g.size.width
            let fill = min(1, max(0, (Double(c.minutes) / Double(total) - x) * Double(hours)))
            let safe = min(1, max(0, (0.8 - x) * Double(hours)))
            ZStack(alignment: .leading) {
              if safe > 0 {
                Rectangle().fill(KP.control)
              } else {
                RoundedRectangle(cornerRadius: 2).strokeBorder(
                  KP.control, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
              }
              Rectangle().fill(KP.warning).frame(width: width * fill)
              Rectangle().fill(KP.focus).frame(width: width * min(fill, safe))
            }.clipShape(RoundedRectangle(cornerRadius: 2))
          }
        }
      }.frame(height: 10).animation(KP.motion(.smooth(duration: 0.4)), value: c.minutes)
      if !c.over {
        Text("The last " + KP.duration(total - c.limit) + " stays open as buffer").font(
          .system(size: 12)
        ).foregroundStyle(KP.secondary)
      }
      if let m = store.suggestion(on: date) {
        let tomorrow = store.calendar.isDate(m.target, inSameDayAs: store.day(1))
        let name = tomorrow ? "tomorrow" : m.target.formatted(.dateTime.weekday(.wide))
        VStack(alignment: .leading, spacing: 10) {
          Text(
            "Today is filling up. Moving \(m.task.title) to \(name) "
              + (m.clears
                ? "keeps your buffer free." : "gives you \(KP.duration(m.relief)) back.")
          )
          .fixedSize(horizontal: false, vertical: true)
          HStack {
            PillButton(title: "Move to " + name, fill: KP.warning, ink: .black) { store.move(m) }
            PillButton(title: "Keep it", fill: KP.control) { store.keep(date) }
          }.lineLimit(1).minimumScaleFactor(0.75)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background(
          KP.warningTint, in: RoundedRectangle(cornerRadius: 14))
      }
    }.font(.system(size: 14))
  }
}
struct CalendarBlock: View {
  @Environment(Store.self) var store
  var item: AgendaItem
  var title: String? = nil
  var body: some View {
    let task = store.task(item.id)
    let hue = store.color(item)
    let buffer: Bool = {
      if case .event(let event) = item { return event.kind != .event }
      return false
    }()
    let done = task?.done == true
    let text = title ?? item.label
    GeometryReader { g in
      HStack(alignment: .top, spacing: 5) {
        if let task {
          Button {
            store.toggleDone(task)
          } label: {
            Image(systemName: done ? "circle.fill" : "circle").font(
              .system(size: 11, weight: .medium)
            ).foregroundStyle(hue.ink)
          }.buttonStyle(.plain)
        } else if !buffer {
          Capsule().fill(hue.ink).frame(width: 3)
        }
        VStack(alignment: .leading, spacing: 1) {
          Text(text).font(.system(size: 12, weight: .medium)).lineLimit(g.size.height > 64 ? 2 : 1)
          if !buffer && g.size.height >= 45 {
            Text(KP.time(item.start) + "–" + KP.time(item.end)).font(.system(size: 11)).lineLimit(1)
              .minimumScaleFactor(0.75)
          }
        }
      }.padding(.horizontal, 7).padding(.vertical, min(7, max(0, (g.size.height - 15) / 2))).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
      ).foregroundStyle(buffer || done ? KP.secondary : hue.ink).background(
        buffer ? .clear : done ? KP.raised : hue.tint, in: RoundedRectangle(cornerRadius: 7)
      ).overlay {
        if buffer {
          RoundedRectangle(cornerRadius: 7).strokeBorder(
            KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
      }.clipped()
    }
  }
}

/// A list that scrolls with its scroll bar in the page margin, so the bar never covers the rows.
struct MarginScroll<Content: View>: View {
  /// The empty space to the right of the list.
  let margin: CGFloat
  @ViewBuilder let content: Content
  var body: some View {
    ScrollView { content.padding(.trailing, margin) }.padding(.trailing, -margin)
  }
}
