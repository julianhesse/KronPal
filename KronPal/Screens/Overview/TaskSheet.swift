import SwiftUI

struct OverviewDraft: Identifiable {
  let id = UUID()
  let task: WorkItem?
  var title: String
  var project: UUID?
  var minutes: String
  var scheduled: Bool
  var date: Date

  init(task: WorkItem?, date: Date) {
    self.task = task
    title = task?.title ?? ""
    project = task?.projectID
    minutes = String(task?.minutes ?? 30)
    scheduled = task?.start != nil
    self.date = task?.start ?? date
  }

  var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  var duration: Int? {
    guard let n = Int(minutes), n > 0, n <= Int.max / 60 else { return nil }
    return n
  }

  func save(in store: Store) -> WorkItem? {
    guard !name.isEmpty, let duration else { return nil }
    let start = scheduled ? date : nil
    if let task {
      store.update(task.id) {
        $0.title = name
        $0.start = start
        if duration != task.minutes { $0.duration = duration }
      }
      return store.task(task.id)
    }
    return store.addTask(name, projectID: project, estimate: duration, start: start)
  }
}

struct TaskSheet: View {
  @Environment(Store.self) var store
  @Environment(\.dismiss) var dismiss
  @State var draft: OverviewDraft
  @State private var deleting = false
  var invalid: Bool { draft.name.isEmpty || draft.duration == nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(draft.task == nil ? "New task" : "Edit task").font(.title2.bold())
      TextField("Task title", text: $draft.title).textFieldStyle(.roundedBorder)
      if draft.task == nil {
        Picker("Project", selection: $draft.project) {
          Text("Inbox").tag(nil as UUID?)
          ForEach(store.data.projects) { p in Text(p.name).tag(Optional(p.id)) }
        }
      }
      HStack {
        Text(draft.task == nil ? "Estimate" : "Duration")
        Spacer()
        TextField("Minutes", text: $draft.minutes).frame(width: 80)
        Text("minutes")
      }
      if draft.duration == nil {
        Text("Enter a positive whole number of minutes.").foregroundStyle(KP.urgent)
      }
      Toggle("Schedule", isOn: $draft.scheduled)
      if draft.scheduled {
        DatePicker("Start", selection: $draft.date, displayedComponents: [.date, .hourAndMinute])
      }
      if let task = draft.task {
        HStack {
          Button("Delete", role: .destructive) { deleting = true }
          Spacer()
          if !task.done {
            Button("Start focus") {
              if let work = draft.save(in: store) {
                if store.current?.id != work.id {
                  store.start(work)
                } else if !store.running {
                  store.resume()
                }
                dismiss()
                store.screen = .focus
              }
            }.disabled(invalid)
          }
          Button(task.done ? "Reopen" : "Complete") {
            if let work = draft.save(in: store) {
              store.toggleDone(work)
              dismiss()
            }
          }.disabled(invalid)
        }.confirmationDialog("Delete this task and its subtasks?", isPresented: $deleting) {
          Button("Delete", role: .destructive) {
            store.delete(task)
            dismiss()
          }
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(draft.task == nil ? "Create" : "Save") {
          if draft.save(in: store) != nil { dismiss() }
        }.keyboardShortcut(.defaultAction).disabled(invalid)
      }
    }.padding(24).frame(width: 400)
  }
}
