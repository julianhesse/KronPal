import SwiftUI

struct TodayPanel: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 23) {
        VStack(alignment: .leading, spacing: 10) {
          Text("Today")
          CapacityView(date: store.today).fontWeight(.regular)
        }
        section("Needs attention", store.attention, empty: "You’re all caught up.") { task in
          if let deadline = task.deadline, store.overdue(task) {
            let format =
              deadline >= store.day(-6)
              ? deadline.formatted(.dateTime.weekday(.wide))
              : deadline.formatted(.dateTime.month().day().year())
            return "Overdue since " + format
          }
          let weeks =
            (store.calendar.dateComponents([.day], from: task.touched, to: store.now).day ?? 0) / 7
          return "Untouched for \(weeks) weeks"
        }
        section("Anytime today", store.anytime, empty: "Use New to add a task without a time.") {
          store.project($0.projectID)?.name ?? "Inbox"
        }
        let scheduled = store.upcoming.compactMap { item -> WorkItem? in
          if case .task(let t) = item, item.start < store.day(1) { return t }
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

  func section(_ title: String, _ tasks: [WorkItem], empty: String, subtitle: (WorkItem) -> String)
    -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).padding(.bottom, 2)
      if tasks.isEmpty { Text(empty).font(.system(size: 13)).foregroundStyle(KP.secondary) }
      ForEach(tasks.map { ($0, subtitle($0)) }, id: \.0.id) { task, detail in
        let remaining = max(0, task.minutes - Int(store.invested(task.id) / 60))
        TaskRow(
          task: task, subtitle: detail, trailing: KP.duration(remaining),
          title: task.title.replacingOccurrences(
            of: "Practice problems, set", with: "Practice, set")
        )
        .fontWeight(.regular).contentShape(Rectangle()).onTapGesture {
          editor.open(TaskDraft(task, store: store), at: .panel(task.id), in: store)
        }.help(task.title).taskPopover(.panel(task.id), edge: .leading)
      }
    }
  }
}
