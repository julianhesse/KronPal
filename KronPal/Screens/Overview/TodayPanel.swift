import SwiftUI

struct TodayPanel: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  @State private var linger = DoneLinger()
  @State private var showsAll = false
  /// Tasks without a date to suggest at once. More would hide what matters today.
  private static let suggestions = 3
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 23) {
        VStack(alignment: .leading, spacing: 10) {
          Text("Today")
          CapacityView(date: store.today).fontWeight(.regular)
        }
        let attention = store.attention
        let flagged = Set(attention.map(\.id))
        let open = store.stillOpen.filter { !flagged.contains($0.id) }
        section("Still open", open, reschedule: true) { task in
          store.plannedLabel(task.start!)
        }
        section("Needs attention", attention, empty: "You’re all caught up.") { task in
          if store.habit(task) != nil || store.overdue(task), let label = store.deadlineLabel(task) { return label }
          let weeks =
            (store.calendar.dateComponents([.day], from: task.touched, to: store.minute).day ?? 0) / 7
          return "Untouched for \(weeks) weeks"
        }
        let anytime = store.anytime
        let few = anytime.count { $0.deadline != nil } + Self.suggestions
        VStack(alignment: .leading, spacing: 8) {
          section(
            "Anytime today", showsAll ? anytime : Array(anytime.prefix(few)),
            empty: "Use New to add a task without a time."
          ) { task in
            let place = store.project(task.projectID)?.name ?? "Inbox"
            return task.deadline == nil ? place : "Due today · " + place
          }
          if anytime.count > few {
            Button(showsAll ? "Show fewer" : "Show \(anytime.count - few) more") {
              withAnimation(KP.motion(.smooth(duration: 0.3))) { showsAll.toggle() }
            }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(KP.secondary)
              .padding(.leading, 11)
          }
        }
        let scheduled = store.upcoming.compactMap { item -> WorkItem? in
          if case .task(let t) = item, item.start < store.day(1), !flagged.contains(t.id) {
            return t
          }
          return nil
        }
        section("Scheduled", scheduled, empty: "No more tasks scheduled today.") { task in
          let item = AgendaItem.task(task)
          return store.timeRange(item)
        }
      }.font(.system(size: 15, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 23)
        .frame(maxWidth: .infinity, alignment: .leading)
    }.background(KP.surface)
  }

  @ViewBuilder private func section(
    _ title: String, _ tasks: [WorkItem], empty: String? = nil, reschedule: Bool = false,
    subtitle: (WorkItem) -> String
  ) -> some View {
    let rows = linger.rows(tasks, in: title, store: store) { $0 }
    let content = VStack(alignment: .leading, spacing: 8) {
      Text(title).padding(.bottom, 2)
      if rows.isEmpty, let empty {
        Text(empty).font(.system(size: 13)).foregroundStyle(KP.secondary)
      }
      ForEach(rows.map { ($0, linger.detail($0.id) ?? subtitle($0)) }, id: \.0.id) { task, detail in
        let remaining = max(0, task.minutes - Int(store.invested(task.id) / 60))
        TaskRow(
          task: task, subtitle: detail, trailing: KP.duration(remaining),
          title: task.title.replacingOccurrences(
            of: "Practice problems, set", with: "Practice, set"),
          willToggle: {
            linger.willToggle(
              task, in: title, at: rows.firstIndex { $0.id == task.id } ?? 0, detail: detail)
          }
        )
        .fontWeight(.regular).contentShape(Rectangle()).onTapGesture {
          // A task just ticked off is about to leave and would take the popover with it.
          guard !task.done else { return }
          editor.open(TaskDraft(task, store: store), at: .panel(task.id), in: store)
        }.help(task.title).draggable(task).taskPopover(.panel(task.id), edge: .leading)
        .contextMenu {
          if reschedule && !task.done {
            Button("Move to tomorrow") { store.moveToTomorrow(task) }
            Button("Remove time") { store.removeTime(task) }
          }
        }
      }
    }
    if !rows.isEmpty || empty != nil { content }
  }
}

extension View {
  /// An open task that can be dropped on the calendar.
  @ViewBuilder fileprivate func draggable(_ task: WorkItem) -> some View {
    if task.done { self } else { planDrag(.task(task.id)) }
  }
}

extension Store {
  func plannedLabel(_ start: Date) -> String {
    let time = KP.time(start)
    if start >= today { return "Planned for " + time }
    if start >= day(-1) { return "Planned for yesterday, " + time }
    let date =
      start >= day(-6)
      ? start.formatted(.dateTime.weekday(.wide))
      : start.formatted(.dateTime.month().day().year())
    return "Planned for " + date + ", " + time
  }
}
