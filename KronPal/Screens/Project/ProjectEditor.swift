import SwiftUI

struct ProjectDraft: Identifiable {
  enum Kind {
    case project(Project)
    case group(TaskGroup?)
    case remove(TaskGroup)
    case new(UUID?, UUID?)
    case task(WorkItem)
    case note
  }
  let id = UUID()
  let kind: Kind
  var title = ""
  var heading = ""
  var color = Hue.blue
  var groupID: UUID?
  var estimate = "30"
  var duration = "30"
  var scheduled = false
  var due = false
  var start: Date
  var deadline: Date
  init(_ kind: Kind, store: Store) {
    self.kind = kind
    start = store.calendar.date(bySetting: .second, value: 0, of: store.now) ?? store.now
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
    case .new(let group, let parent):
      heading = parent == nil ? "New task" : "New subtask"
      groupID = group
    case .task(let task):
      heading = "Edit task"
      title = task.title
      estimate = String(task.estimate)
      duration = String(task.minutes)
      scheduled = task.start != nil
      start = task.start ?? start
      due = task.deadline != nil
      deadline = task.deadline ?? store.today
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
  var valid: Bool {
    !clean.isEmpty && (1...525600).contains(Int(draft.estimate) ?? 0)
      && (!draft.scheduled || (1...525600).contains(Int(draft.duration) ?? 0))
  }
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
          Picker("Color", selection: $draft.color) {
            ForEach(Hue.allCases, id: \.self) { hue in Text(hue.rawValue.capitalized).tag(hue) }
          }
          deadline
        case .new, .task:
          if case .new(_, nil) = draft.kind {
            Picker("Group", selection: $draft.groupID) {
              ForEach(project.groups) { group in Text(group.name).tag(Optional(group.id)) }
            }
          }
          TextField("Estimate in minutes", text: $draft.estimate).labelsHidden()
            .onChange(of: draft.estimate) { old, new in
              if draft.duration == old { draft.duration = new }
            }
            .modifier(MinuteLabel(label: "Estimate (minutes)"))
          Toggle("Schedule", isOn: $draft.scheduled)
          if draft.scheduled {
            DatePicker("Start", selection: $draft.start)
            TextField("Duration", text: $draft.duration).modifier(
              MinuteLabel(label: "Duration (minutes)"))
          }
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
      if let j = project.groups.firstIndex(where: { $0.id == group?.id }) {
        store.data.projects[i].groups[j].name = clean
      } else {
        store.data.projects[i].groups.append(TaskGroup(name: clean))
      }
    case .remove(let group):
      var groups = project.groups.filter { $0.id != group.id }
      if groups.isEmpty { groups.append(TaskGroup(name: "Tasks")) }
      var data = store.data
      data.projects[i].groups = groups
      for j in data.tasks.indices where data.tasks[j].groupID == group.id {
        data.tasks[j].groupID = groups[0].id
      }
      store.data = data
      reveal(groups[0].id)
    case .new, .task:
      let id: UUID
      if case .task(let task) = draft.kind {
        id = task.id
      } else if case .new(_, let parent) = draft.kind {
        id =
          store.addTask(clean, projectID: project.id, groupID: draft.groupID, parentID: parent).id
        if let parent { reveal(parent) }
        if let group = draft.groupID { reveal(group) }
      } else {
        return
      }
      store.update(id) {
        $0.title = clean
        $0.estimate = Int(draft.estimate) ?? 30
        $0.start = draft.scheduled ? draft.start : nil
        $0.duration = draft.scheduled ? Int(draft.duration) : nil
        $0.deadline = due
      }
    }
  }
}

private struct MinuteLabel: ViewModifier {
  let label: String
  func body(content: Content) -> some View {
    HStack {
      Text(label)
      content.accessibilityLabel(label)
    }
  }
}
