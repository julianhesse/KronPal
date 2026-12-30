import SwiftUI

/// Time left until a habit is due. The words next to it say the same without color.
struct HealthBar: View {
  let habit: HabitState
  var width: CGFloat? = 32
  private var color: Color {
    habit.isLow ? KP.now : habit.health <= 0.5 ? KP.warning : KP.focus
  }
  var body: some View {
    GeometryReader { g in
      Capsule().fill(.white.opacity(0.14))
      // A bit is always left, so an empty bar still shows its color.
      Capsule().fill(color).frame(width: max(g.size.height, g.size.width * habit.health))
    }.frame(width: width, height: 5)
      .animation(KP.motion(.smooth(duration: 0.4)), value: habit.health)
      .accessibilityElement().accessibilityLabel("Health")
      .accessibilityValue("\(Int((habit.health * 100).rounded())) percent")
  }
}

/// Whether and when a task comes back, and how it has been going.
struct RepeatFields: View {
  @Environment(Store.self) private var store
  @Binding var draft: TaskDraft
  /// What is being typed, which can be empty for a moment.
  @State private var count: String

  private enum Kind: String, CaseIterable {
    case never = "Never", after = "After a while", on = "On fixed days"
  }
  init(draft: Binding<TaskDraft>) {
    _draft = draft
    _count = State(initialValue: Self.count(draft.wrappedValue.rhythm))
  }
  private static func count(_ rhythm: Rhythm?) -> String {
    if case .after(let count, _) = rhythm { String(count) } else { "1" }
  }

  var body: some View {
    HStack {
      Text("Repeat")
      Spacer()
      Picker("Repeat", selection: kind) {
        ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) }
      }.labelsHidden().fixedSize()
    }
    switch draft.rhythm {
    case .after(let current, let unit):
      HStack {
        Text("Every")
        Spacer()
        TextField("1", text: $count).multilineTextAlignment(.trailing).frame(width: 44)
          .accessibilityLabel("Number")
          .onChange(of: count) {
            guard let number = Int(count), (1...Rhythm.longest).contains(number),
              case .after(_, let unit) = draft.rhythm
            else { return }
            draft.rhythm = .after(number, unit)
          }
        Picker(
          "Unit", selection: Binding(get: { unit }, set: { draft.rhythm = .after(current, $0) })
        ) {
          ForEach(Rhythm.Unit.allCases, id: \.self) {
            Text(current == 1 ? $0.rawValue : $0.rawValue + "s")
          }
        }.labelsHidden().fixedSize()
      }
    case .on(let days): weekdays(days)
    case nil: EmptyView()
    }
    if let rhythm = draft.rhythm { progress(draft.habit(rhythm, in: store)) }
  }

  private var kind: Binding<Kind> {
    Binding {
      switch draft.rhythm {
      case .after: .after
      case .on: .on
      case nil: .never
      }
    } set: { kind in
      switch kind {
      case .never: draft.rhythm = nil
      case .after: draft.rhythm = .standard
      case .on: draft.rhythm = .on([Day(store.today, in: store.calendar).weekday])
      }
      count = Self.count(draft.rhythm)
    }
  }

  private func weekdays(_ days: Set<Int>) -> some View {
    // Calendars count from Sunday as 1.
    let first = (store.calendar.firstWeekday + 5) % 7
    return HStack(spacing: 4) {
      ForEach(0..<7, id: \.self) { i in
        let day = (first + i) % 7 + 1
        let name = Rhythm.weekdays[day - 1].capitalized
        let isOn = days.contains(day)
        Button {
          // One day always stays.
          let new = days.symmetricDifference([day])
          if !new.isEmpty { draft.rhythm = .on(new) }
        } label: {
          Text(name.prefix(2)).font(.system(size: 12, weight: .medium))
            .foregroundStyle(isOn ? .black : .primary).frame(maxWidth: .infinity).frame(height: 24)
            .background(
              isOn ? AnyShapeStyle(KP.focus) : AnyShapeStyle(.quaternary),
              in: RoundedRectangle(cornerRadius: 6)
            ).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name)
          .accessibilityAddTraits(isOn ? .isSelected : [])
      }
    }
  }

  @ViewBuilder private func progress(_ habit: HabitState) -> some View {
    HStack(spacing: 10) {
      HealthBar(habit: habit, width: nil)
      Text(store.dueLabel(habit)).foregroundStyle(habit.isLate ? KP.urgent : .secondary)
        .fixedSize()
    }
    HStack {
      Text("Last done")
      Spacer()
      if let last = draft.lastDone {
        DatePicker(
          "Last done",
          selection: Binding(
            get: { last.date(in: store.calendar) },
            set: { draft.lastDone = Day($0, in: store.calendar) }),
          in: ...store.now, displayedComponents: .date
        ).labelsHidden()
        Button {
          draft.lastDone = nil
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this time")
          .accessibilityLabel("Remove the last time")
      } else {
        Button("Add day") { draft.lastDone = Day(store.today, in: store.calendar) }
      }
    }.frame(minHeight: 22)
    if habit.recent.count > 1 {
      HStack(spacing: 6) {
        ForEach(habit.recent, id: \.day) { time in
          let date = time.day.date(in: store.calendar).formatted(.dateTime.month().day())
          let label = date + (time.onTime ? ", on time" : time.wasDone ? ", late" : ", missed")
          Image(systemName: time.onTime ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(time.onTime ? KP.focus : KP.secondary).help(label)
            .accessibilityLabel(label)
        }
      }.font(.system(size: 14))
    }
    if let text = habit.consistency { Text(text).foregroundStyle(.secondary) }
  }
}
