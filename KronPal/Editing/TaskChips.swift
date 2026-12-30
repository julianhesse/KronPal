import SwiftUI

/// Buttons to plan, estimate, move and start a task.
struct TaskChips: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  @Binding var edit: InlineEdit
  let close: (_ save: Bool) -> Void
  let end: () -> Void
  /// Menus notice clicks before `ClickAway` can hold them back. The end of the double click that
  /// brought up this row must not open one.
  @State private var opensMenus = false

  var body: some View {
    ViewThatFits(in: .horizontal) {
      chips(labels: true)
      chips(labels: false)
    }
    #if os(macOS)
      .task {
        if [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type) {
          try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        }
        opensMenus = true
      }
    #else
      .onAppear { opensMenus = true }
    #endif
    // Outside, or it would close when there is suddenly less room.
    .popover(
      isPresented: Binding(get: { edit.draft != nil }, set: { if !$0 { close(true) } }),
      attachmentAnchor: .point(.bottomLeading), arrowEdge: .bottom
    ) {
      WhenEditor(
        draft: Binding(
          get: { edit.draft ?? TaskDraft(task, store: store) },
          set: { if edit.draft != nil { edit.draft = $0 } }), close: close
      ).environment(store)
    }
  }
  private func chips(labels: Bool) -> some View {
    // A task without a name can neither leave nor start. While its title is typed, that counts.
    let isUnnamed = edit.name.isEmpty
    return HStack(spacing: 6) {
      Button {
        edit.draft = TaskDraft(task, store: store)
      } label: {
        when(labels: labels)
      }.help("Time, deadline and repeat").accessibilityLabel("Time, deadline and repeat")
      Menu {
        ForEach([5, 10, 15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { minutes in
          Button(KP.duration(minutes)) { estimate(minutes) }
        }
      } label: {
        chip("timer", labels ? KP.duration(task.estimate) : nil)
      }.allowsHitTesting(opensMenus).help("Estimate").accessibilityLabel("Estimate")
      Menu {
        ProjectChoices(projects: store.activeProjects) { project, group in
          end()
          store.file(task, projectID: project, groupID: group)
        }
      } label: {
        // In the inbox this is what a task is waiting for.
        chip("folder", labels && task.projectID == nil ? "Move to" : nil)
      }.disabled(isUnnamed || store.activeProjects.isEmpty).allowsHitTesting(opensMenus)
        .help("Move to a project")
        .accessibilityLabel("Move to a project")
      Button {
        store.change(task.id) { store.setImportant(task, !task.important) }
      } label: {
        chip(task.important ? "star.fill" : "star", nil)
      }.help(task.important ? "Not important" : "Mark as important")
        .accessibilityLabel("Important").accessibilityAddTraits(task.important ? .isSelected : [])
      if !task.done {
        Button {
          end()
          if let task = store.task(task.id) { store.focus(on: task) }
        } label: {
          chip("play.fill", nil)
        }.disabled(isUnnamed).help("Start focus").accessibilityLabel("Start focus")
      }
    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
  }
  /// Everything about when in one place. Only what is set takes up room.
  private func when(labels: Bool) -> some View {
    let habit = store.habit(task)
    let due =
      habit.map(store.dueLabel)
      ?? task.deadline.map {
        $0.formatted(.dateTime.month().day()) + (store.dueTime(task).map { ", " + $0 } ?? "")
      }
    return HStack(spacing: 10) {
      if task.start != nil || due == nil {
        part("calendar", labels ? task.start.map(store.sessionLabel) ?? "Plan" : nil)
      }
      if let due {
        part(habit == nil ? "flag.fill" : "repeat", labels ? due : nil)
          .foregroundStyle(store.overdue(task) ? KP.urgent : store.color(task).ink)
      }
    }.modifier(ChipShape())
  }
  private func chip(_ icon: String, _ label: String?) -> some View {
    part(icon, label).modifier(ChipShape())
  }
  private func part(_ icon: String, _ label: String?) -> some View {
    HStack(spacing: 5) {
      Image(systemName: icon)
      if let label { Text(label) }
    }
  }
  private func estimate(_ minutes: Int) {
    store.change(task.id) {
      store.undoable("Edit") { store.update(task.id) { $0.estimate = minutes } }
    }
  }
}
private struct ChipShape: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 10)
      .frame(height: 24).background(.white.opacity(0.09), in: Capsule()).contentShape(Capsule())
  }
}

/// Time, deadline and rhythm of a task in its row.
private struct WhenEditor: View {
  @Binding var draft: TaskDraft
  let close: (_ save: Bool) -> Void
  var body: some View {
    WhenFields(draft: $draft, picking: !draft.due && draft.rhythm == nil)
      .font(.system(size: 13)).foregroundStyle(Color.primary).padding(14).frame(width: 290)
      #if os(macOS)
        .onExitCommand { close(false) }
      #endif
  }
}
