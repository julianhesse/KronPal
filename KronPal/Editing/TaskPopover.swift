import SwiftUI

struct TaskPopover: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let place: TaskEditor.Anchor
  @State var draft: TaskDraft
  @FocusState private var line: TaskLine?
  @State private var titleSelection: TextSelection?

  private var hue: Tone { store.color(draft) }

  var body: some View {
    let task = store.task(draft.taskID)
    let reminder = task.flatMap { store.isSyncedReminder($0) ? $0 : nil }
    let ticked = task.map(store.ticked) == true
    VStack(alignment: .leading, spacing: 10) {
      if task == nil { EntryKind() }
      HStack(spacing: 10) {
        Capsule().fill(hue.ink).frame(width: 4)
        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let reminder {
              Text(reminder.title).textSelection(.enabled).lineLimit(4)
              Spacer(minLength: 0)
            } else {
              TextField(
                "New task", text: $draft.title, selection: $titleSelection, axis: .vertical
              ).textFieldStyle(.plain)
                .lineLimit(1...4).focused($line, equals: .title)
                .onSubmit { editor.close(in: store) }
                .onKeyPress(keys: [.return], phases: .down) { press in
                  if press.modifiers.contains(.shift) {
                    line = .notes
                  } else {
                    editor.close(in: store)
                  }
                  return .handled
                }
            }
            ImportantButton(important: $draft.important)
          }.font(.system(size: 17, weight: .semibold))
          NotesField(text: $draft.notes, line: $line).nextLine { line = .tags }
          TagField(tags: $draft.tags, typed: $draft.newTag, line: $line)
            .nextLine {
              line = reminder == nil ? .title : .notes
              // Focusing selects everything, and the next key would replace the title.
              Task { titleSelection = TextSelection(insertionPoint: draft.title.endIndex) }
            }
        }.padding(.vertical, 10)
      }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      WhenFields(draft: $draft).padding(.vertical, 10).modifier(PopoverCard())
      VStack(spacing: 8) {
        HStack {
          Text("Project")
          Spacer()
          projectMenu
        }
        Divider()
        HStack {
          Text("Estimate")
          Spacer()
          TextField("30", text: $draft.estimate).multilineTextAlignment(.trailing).frame(width: 54)
            .accessibilityLabel("Estimate in minutes")
          Text("min").foregroundStyle(.secondary)
        }
        if draft.validEstimate == nil {
          Text("Use whole minutes, for example 45.").font(.system(size: 11))
            .foregroundStyle(KP.urgent).frame(maxWidth: .infinity, alignment: .leading)
        }
      }.padding(.vertical, 10).modifier(PopoverCard())
      if let date = task?.completed {
        Text("Done " + date.formatted(date: .abbreviated, time: .shortened))
          .foregroundStyle(.secondary)
      }
      if reminder != nil {
        Text("Title and deadline come from Apple Reminders. Change them there.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if let task {
          Button("Delete", role: .destructive) { editor.delete(task, in: store) }
            .keyboardShortcut("d").help("Delete task (⌘D)")
          Spacer()
          Button(ticked ? "Reopen" : "Complete") {
            editor.close(in: store)
            withAnimation(KP.motion(.smooth(duration: 0.35))) { store.toggleDone(task) }
          }
          if !task.done {
            Button("Start focus") {
              editor.close(in: store)
              if let task = store.task(task.id) { store.start(task) }
              store.screen = .focus
            }.buttonStyle(FocusButtonStyle())
          }
        } else {
          Button("Cancel") { editor.close(in: store, save: false) }
            .keyboardShortcut("d").help("Drop this task (⌘D)")
          Spacer()
          Button("Add task") { editor.close(in: store) }.disabled(draft.name.isEmpty)
            .buttonStyle(FocusButtonStyle())
        }
      }
    }.font(.system(size: 13)).padding(14).frame(width: 320)
      #if os(macOS)
        .onExitCommand { editor.escape(in: store) }
      #endif
      .onChange(of: editor.openings) {
        if editor.anchor == place, let current = editor.draft { draft = current }
      }
      .onChange(of: draft) { if editor.draft != nil { editor.draft = draft } }
      .onAppear { if draft.taskID == nil { line = .title } }
      .continuesTitle(draft.taskID == nil ? draft.title : "", $titleSelection, line: line)
  }

  private var projectMenu: some View {
    Menu {
      Button("Inbox") { assign(nil, nil) }
      ProjectChoices(projects: store.activeProjects) { assign($0, $1) }
    } label: {
      let project = store.project(draft.projectID)
      let group = project?.groups.first { $0.id == draft.groupID }
      let detail = (project?.groups.count ?? 0) > 1 ? group.map { ", " + $0.name } ?? "" : ""
      Text((project?.name ?? "Inbox") + detail).lineLimit(1)
    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 210, alignment: .trailing)
  }
  private func assign(_ project: UUID?, _ group: UUID?) {
    if draft.projectID != project || draft.groupID != group { draft.parentID = nil }
    draft.projectID = project
    draft.groupID = group
  }
}

/// Stays readable when the window is inactive, unlike the system's prominent style.
struct FocusButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.fontWeight(.medium).foregroundStyle(.black)
      .padding(.horizontal, 10).frame(height: 22)
      .background(KP.focus, in: RoundedRectangle(cornerRadius: 6))
      .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
  }
}

struct PopoverCard: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
  }
}
