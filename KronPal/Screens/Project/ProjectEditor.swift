import SwiftUI

struct ProjectDraft: Identifiable {
  enum Kind {
    case project(Project)
    case group(TaskGroup?)
    case remove(TaskGroup)
    case note
  }
  let id = UUID()
  let kind: Kind
  var title = ""
  var heading = ""
  var color = Hue.blue
  var due = false
  var deadline: Date
  init(_ kind: Kind, store: Store) {
    self.kind = kind
    deadline = store.today
    switch kind {
    case .project(let p):
      heading = "Edit project"
      title = p.name
      color = p.color
      due = p.deadline != nil
      deadline = p.deadline ?? store.today
    case .group(let g):
      heading = g == nil ? "New group" : "Rename group"
      title = g?.name ?? ""
    case .remove(let g):
      heading = "Remove group"
      title = g.name
    case .note: heading = "New note"
    }
  }
}

struct ProjectEditor: View {
  let project: Project
  @State var draft: ProjectDraft
  let reveal: (UUID) -> Void
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  var clean: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }
  var valid: Bool { !clean.isEmpty }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(draft.heading).font(.title2)
      if case .remove(let group) = draft.kind {
        let target = project.groups.first { $0.id != group.id }?.name ?? "Tasks"
        Text("Remove “\(group.name)”? Its tasks will move to “\(target)”.").lineLimit(5)
      } else {
        if case .note = draft.kind {
          TextField("Note", text: $draft.title, axis: .vertical).lineLimit(3...8)
        } else {
          TextField("Name", text: $draft.title)
        }
        switch draft.kind {
        case .project:
          ColorPalette(selection: draft.color) { draft.color = $0 }
          deadline
        default: EmptyView()
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        if case .remove = draft.kind {
          Button("Remove", role: .destructive) { save() }
        } else {
          Button("Save") { save() }.disabled(!valid).keyboardShortcut(.defaultAction)
        }
      }
    }.padding(24).frame(width: 410)
  }
  @ViewBuilder var deadline: some View {
    Toggle("Deadline", isOn: $draft.due)
    if draft.due { DatePicker("Due", selection: $draft.deadline, displayedComponents: .date) }
  }
  func save() {
    draft.apply(to: project, store: store, reveal: reveal)
    dismiss()
  }
}

extension ProjectDraft {
  func apply(to project: Project, store: Store, reveal: (UUID) -> Void = { _ in }) {
    let draft = self
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let i = store.data.projects.firstIndex(where: { $0.id == project.id }) else { return }
    let due = draft.due ? store.day(0, from: draft.deadline) : nil
    switch draft.kind {
    case .project:
      var p = store.data.projects[i]
      p.name = clean
      p.color = draft.color
      p.deadline = due
      store.data.projects[i] = p
    case .note: store.addNote(clean, projectID: project.id)
    case .group(let group):
      if let j = store.data.projects[i].groups.firstIndex(where: { $0.id == group?.id }) {
        store.data.projects[i].groups[j].name = clean
      } else {
        store.data.projects[i].groups.append(TaskGroup(name: clean))
      }
    case .remove(let group):
      var data = store.data
      data.projects[i].groups.removeAll { $0.id == group.id }
      // Archived groups are no place for its tasks.
      if data.projects[i].withoutArchive.groups.isEmpty {
        data.projects[i].groups.append(TaskGroup(name: "Tasks"))
      }
      let target = data.projects[i].mainGroup!.id
      for j in data.tasks.indices where data.tasks[j].groupID == group.id {
        data.tasks[j].groupID = target
      }
      for j in data.blocks.indices where data.blocks[j].groupID == group.id {
        data.blocks[j].groupID = target
      }
      store.data = data
      reveal(target)
    }
  }
}
