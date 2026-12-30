import SwiftUI

/// Time set aside for a project: what for, when, and what is left to do in it.
struct TimeBlockPopover: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  let id: UUID

  var body: some View {
    if let block = store.block(id), let project = store.project(block.projectID)?.withoutArchive {
      let hue = store.color(block)
      let tasks = store.openTasks(in: block)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          Capsule().fill(hue.ink).frame(width: 4)
          VStack(alignment: .leading, spacing: 2) {
            Text(project.name).font(.system(size: 17, weight: .semibold)).lineLimit(2)
            if project.groups.count > 1 {
              Menu(project.groups.first { $0.id == block.groupID }?.name ?? "All groups") {
                Button("All groups") { store.updateBlock(id) { $0.groupID = nil } }
                Divider()
                ForEach(project.groups) { group in
                  Button(group.name) { store.updateBlock(id) { $0.groupID = group.id } }
                }
              }.fixedSize().help("What this time is for")
            }
          }.padding(.vertical, 10)
          Spacer(minLength: 0)
        }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
        VStack(alignment: .leading, spacing: 8) { ScheduleFields(draft: time(block)) }
          .padding(.vertical, 10).modifier(PopoverCard())
        VStack(alignment: .leading, spacing: 6) {
          if tasks.isEmpty { Text("No open tasks left here").foregroundStyle(.secondary) }
          ForEach(tasks.prefix(4)) { task in
            HStack {
              Text(task.title).lineLimit(1)
              Spacer()
              Text(KP.duration(task.minutes)).foregroundStyle(.secondary)
            }.help(task.title)
          }
          if tasks.count > 4 { Text("+\(tasks.count - 4) more").foregroundStyle(.secondary) }
        }.padding(.vertical, 10).modifier(PopoverCard())
        HStack {
          Button("Delete", role: .destructive) { remove() }
          Spacer()
          Button("Start focus") {
            editor.close(in: store)
            store.focus(on: block)
          }.buttonStyle(FocusButtonStyle()).help("Choose what to work on")
        }
      }.font(.system(size: 13)).padding(14).frame(width: 320)
    }
  }

  private func remove() {
    editor.close(in: store)
    editor.deselect()
    store.deleteBlock(id)
  }
  /// The same fields as for a task. Taking the time away removes the block.
  private func time(_ block: TimeBlock) -> Binding<TaskDraft> {
    Binding {
      var draft = TaskDraft(start: block.start)
      draft.scheduled = true
      draft.length = block.duration
      return draft
    } set: { draft in
      guard draft.scheduled else { return remove() }
      store.updateBlock(id) {
        $0.start = draft.start
        $0.duration = draft.length
      }
    }
  }
}
