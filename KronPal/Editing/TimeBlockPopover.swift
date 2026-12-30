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
              GroupMenu(project: project, group: block.groupID) { group in
                store.updateBlock(id) { $0.groupID = group }
              }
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

/// Picks one group of a project, or all of them.
private struct GroupMenu: View {
  let project: Project
  let group: UUID?
  let pick: (UUID?) -> Void
  var body: some View {
    let name = project.groups.first { $0.id == group }?.name
    Menu(group == nil ? "All groups" : name ?? "Choose a group") {
      Button("All groups") { pick(nil) }
      Divider()
      ForEach(project.groups) { group in Button(group.name) { pick(group.id) } }
    }.fixedSize().help("What this time is for")
  }
}

/// Sets new time aside for a project. It is saved when the popover closes, once it has a project.
struct ProjectTimeEditor: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  let place: TaskEditor.Anchor
  @State var draft: TaskDraft
  @FocusState private var focused: Bool

  var body: some View {
    let project = store.activeProjects.first { $0.id == draft.projectID }
    let ready = project.map { store.canReserve($0.id, group: draft.groupID) } == true
    VStack(alignment: .leading, spacing: 10) {
      EntryKind()
      HStack(spacing: 10) {
        Capsule().fill(store.color(draft).ink).frame(width: 4)
        VStack(alignment: .leading, spacing: 6) {
          Menu(project?.name ?? "Choose a project") {
            ForEach(store.activeProjects) { project in
              Button(project.name) {
                if draft.projectID != project.id { draft.groupID = nil }
                draft.projectID = project.id
              }
            }
          }.fixedSize(horizontal: false, vertical: true).accessibilityLabel("Project")
          // Also when the chosen group is gone, so that another one can be picked.
          if let project, project.groups.count > 1 || draft.groupID != nil {
            GroupMenu(project: project, group: draft.groupID) { draft.groupID = $0 }
          }
        }.padding(.vertical, 10)
        Spacer(minLength: 0)
      }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      VStack(alignment: .leading, spacing: 8) { ScheduleFields(draft: $draft) }
        .padding(.vertical, 10).modifier(PopoverCard())
      HStack {
        Button("Cancel") { editor.close(in: store, save: false) }
          .keyboardShortcut("d").help("Drop this time (⌘D)")
        Spacer()
        Button("Add time") { editor.close(in: store) }.disabled(!ready)
          .buttonStyle(FocusButtonStyle())
      }
    }.font(.system(size: 13)).padding(14).frame(width: 320)
      // Otherwise the date has the focus and keeps Return for itself.
      .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
      .onKeyPress(.return) {
        guard ready else { return .ignored }
        editor.close(in: store)
        return .handled
      }
      #if os(macOS)
        .onExitCommand { editor.escape(in: store) }
      #endif
      .onChange(of: editor.openings) {
        if editor.anchor == place, let current = editor.draft { draft = current }
      }
      .onChange(of: draft) {
        guard editor.draft != nil else { return }
        // Taking the time away leaves nothing to add.
        guard draft.scheduled else { return editor.close(in: store, save: false) }
        editor.draft = draft
      }
  }
}
