import EventKit
import SwiftUI
import UniformTypeIdentifiers

/// A new task, or everything about one that is there.
struct TaskSheet: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var draft: TaskDraft
  @State private var tags: String
  @FocusState private var typing: Bool
  private let task: WorkItem?

  init(_ task: WorkItem, store: Store) {
    let task = store.task(task.id) ?? task
    self.task = task
    let draft = TaskDraft(task, store: store)
    _draft = State(initialValue: draft)
    _tags = State(initialValue: draft.tags.joined(separator: ", "))
  }
  init(_ new: NewTask, store: Store) {
    task = nil
    var draft = TaskDraft(start: new.start ?? store.freeSlot(WorkItem.defaultEstimate))
    draft.projectID = new.projectID
    draft.groupID = new.groupID ?? store.project(new.projectID)?.mainGroup?.id
    draft.scheduled = new.start != nil
    _draft = State(initialValue: draft)
    _tags = State(initialValue: "")
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Title", text: $draft.title, axis: .vertical).font(.system(size: 20))
            .focused($typing).disabled(isReminder)
          TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(1...8)
        }
        Section {
          Menu {
            Button("Inbox") { (draft.projectID, draft.groupID) = (nil, nil) }
            ProjectChoices(projects: store.activeProjects) {
              (draft.projectID, draft.groupID) = ($0, $1)
            }
          } label: {
            LabeledContent("Project") { Text(placeName) }
          }.foregroundStyle(.primary).disabled(draft.parentID != nil)
          Stepper(value: length, in: 5...1440, step: 5) {
            LabeledContent("Length", value: KP.duration(draft.length))
          }
          Toggle("Important", isOn: $draft.important)
        }
        Section {
          Toggle("Planned", isOn: $draft.scheduled.animation())
          if draft.scheduled {
            DatePicker("Start", selection: $draft.start)
            if let free = busyHint { Text(free).font(.footnote).foregroundStyle(KP.warning) }
          }
          if draft.rhythm == nil {
            Group {
              Toggle("Deadline", isOn: $draft.due.animation())
              if draft.due {
                DatePicker("Due", selection: $draft.deadline, displayedComponents: .date)
              }
            }.disabled(isReminder)
            if isReminder {
              Text("Title and deadline can be changed in Apple Reminders.").font(.footnote)
                .foregroundStyle(KP.secondary)
            }
          } else if let task, let habit = store.habit(task) {
            LabeledContent("Repeats", value: store.dueLabel(habit))
          }
        }
        Section {
          TextField("Tags, separated by commas", text: $tags).textInputAutocapitalization(.never)
        }
        if let task, !store.ticked(task) {
          Section {
            Button("Start focus", systemImage: "play.fill") {
              save()
              store.focus(on: task)
            }
          }
        }
        if let task {
          Section {
            Button("Delete", systemImage: "trash", role: .destructive) {
              store.delete(task)
              dismiss()
            }.foregroundStyle(KP.urgent)
          }
        }
      }.navigationTitle(task == nil ? "New task" : "Edit task")
        .navigationBarTitleDisplayMode(.inline).toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark") { dismiss() }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save", systemImage: "checkmark") { save() }.disabled(draft.name.isEmpty)
          }
        }
    }.onAppear { if task == nil { typing = true } }
  }

  /// Apple Reminders decides about the title and the deadline, and would take changes back.
  private var isReminder: Bool { task.map(store.isSyncedReminder) == true }
  /// The length in the calendar is also the estimate, unless they already differ.
  private var length: Binding<Int> {
    Binding { draft.length } set: { draft.length = $0 }
  }
  private var placeName: String {
    guard let project = store.project(draft.projectID) else { return "Inbox" }
    guard project.groups.count > 1,
      let group = project.groups.first(where: { $0.id == draft.groupID })
    else { return project.name }
    return project.name + ", " + group.name
  }
  private var busyHint: String? {
    store.isFree(draft.start, draft.length, except: task?.id)
      ? nil : "Something else is planned at this time."
  }
  private func save() {
    draft.tags = Tag.split(tags)
    draft.save(in: store)
    dismiss()
  }
}

/// Events can be looked at here. Changing them stays in Calendar and on the Mac.
struct EventSheet: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let event: Appointment
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(event.title).font(.system(size: 20)).foregroundStyle(store.color(event).ink)
          LabeledContent(
            store.dayName(event.start),
            value: event.allDay ? "All day" : KP.time(event.start) + "–" + KP.time(event.end))
          if store.leaveTime(event) < event.start {
            LabeledContent("Leave at", value: KP.time(store.leaveTime(event)))
          }
          if let calendar = store.source(event.calendarID) {
            LabeledContent("Calendar", value: calendar.title)
          }
          if let location = event.details?.location { LabeledContent("Location", value: location) }
        }
        if let notes = event.details?.notes { Section("Notes") { Text(notes) } }
        if let link = event.details?.link, let url = WorkItem.links(in: link).first {
          Section { Link(link, destination: url).lineLimit(1) }
        }
      }.navigationTitle("Event").navigationBarTitleDisplayMode(.inline).toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
      }
    }.presentationDetents([.medium, .large])
  }
}

/// Catches a thought without leaving the timer for long.
struct NoteSheet: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @FocusState private var typing: Bool
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Write down a thought, keep going", text: $text, axis: .vertical)
            .lineLimit(2...6).focused($typing)
        }
        let notes = store.data.notes.filter { $0.projectID == nil }
        if !notes.isEmpty {
          Section("Notes for later") {
            ForEach(notes) { note in
              Text(note.text).swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) {
                  store.deleteNote(note)
                }
                Button("Make a task", systemImage: "checklist") {
                  store.addTask(note.text)
                  store.deleteNote(note)
                }.tint(KP.focus)
              }
            }
          }
        }
      }.navigationTitle("Note").navigationBarTitleDisplayMode(.inline).toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", systemImage: "checkmark") {
            store.addNote(clean)
            dismiss()
          }.disabled(clean.isEmpty)
        }
      }
    }.presentationDetents([.medium, .large]).onAppear { typing = true }
  }
  private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct ProjectSheet: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  @Environment(\.dismiss) private var dismiss
  let project: Project?
  @State private var name: String
  @State private var color: Hue
  @State private var due: Bool
  @State private var deadline: Date

  init(_ project: Project?) {
    self.project = project
    _name = State(initialValue: project?.name ?? "")
    _color = State(initialValue: project?.color ?? .blue)
    _due = State(initialValue: project?.deadline != nil)
    _deadline = State(initialValue: project?.deadline ?? .now)
  }
  var body: some View {
    NavigationStack {
      Form {
        Section { TextField("Name", text: $name).font(.system(size: 20)) }
        Section("Color") { ColorPalette(selection: color) { color = $0 }.padding(.vertical, 6) }
        Section {
          Toggle("Deadline", isOn: $due.animation())
          if due { DatePicker("Due", selection: $deadline, displayedComponents: .date) }
        }
      }.navigationTitle(project == nil ? "New project" : "Edit project")
        .navigationBarTitleDisplayMode(.inline).toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark") { dismiss() }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save", systemImage: "checkmark") { save() }.disabled(clean.isEmpty)
          }
        }
    }
  }
  private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func save() {
    let date = due ? store.day(0, from: deadline) : nil
    if let i = store.data.projects.firstIndex(where: { $0.id == project?.id }) {
      var copy = store.data.projects[i]
      (copy.name, copy.color, copy.deadline) = (clean, color, date)
      store.data.projects[i] = copy
    } else {
      router.path = [.project(store.addProject(clean, color: color, deadline: date).id)]
    }
    dismiss()
  }
}

struct PhoneSettings: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var access = SystemNotices.Access.unknown
  @State private var exported: ExportedPlan?
  @State private var exporting = false
  @State private var importing = false
  @State private var picked: URL?

  var body: some View {
    @Bindable var store = store
    NavigationStack {
      Form {
        Section {
          Toggle("Apple Calendar", isOn: connection(.calendar))
          Toggle("Apple Reminders", isOn: connection(.reminders))
          if !store.noAccess.isEmpty { systemSettings("iOS does not let KronPal read them.") }
        } header: {
          Text("Connections")
        } footer: {
          Text("Events show up next to your tasks. Nothing leaves your devices.")
        }
        Section {
          Toggle(
            "Notifications",
            isOn: Binding { store.data.notifications } set: { on in
              store.data.notifications = on
              if on { Task { await ask() } }
            })
          if store.data.notifications {
            if access == .denied { systemSettings("iOS does not allow notifications from KronPal.") }
            Toggle("When a planned task starts", isOn: $store.data.notifyTasks)
            Picker("Before an event", selection: $store.data.notifyEvents) {
              Text("Never").tag(Int?.none)
              ForEach(Store.eventLeads, id: \.self) {
                Text($0 == 0 ? "When it starts" : KP.duration($0) + " before").tag(Int?.some($0))
              }
            }
          }
          Toggle("When the focus time is over", isOn: $store.data.alarms)
          Toggle("Sounds", isOn: $store.data.sounds)
        }
        Section {
          time("Day starts", \.openMinute, in: 0...max(store.data.openMinute, store.data.closeMinute - 30))
          time("Day ends", \.closeMinute, in: min(store.data.closeMinute, store.data.openMinute + 30)...1440)
        } header: {
          Text("Planning")
        } footer: {
          Text("KronPal suggests keeping a fifth of this time free. That is a hint, not a limit.")
        }
        Section {
          Button("Export") {
            do {
              exported = ExportedPlan(data: try store.exportedJSON())
              exporting = true
            } catch { store.errorMessage = error.localizedDescription }
          }
          Button("Import") { importing = true }.disabled(!store.isSaved)
          NavigationLink("Backups") { PhoneBackups() }.disabled(!store.isSaved)
          NavigationLink("Recently deleted") { PhoneDeletions() }.disabled(!store.isSaved)
          if let error = store.backupError {
            Text("The last backup failed. \(error)").foregroundStyle(KP.urgent)
          }
        } header: {
          Text("Data")
        } footer: {
          Text(
            "One JSON file with everything, which KronPal on the Mac also reads and writes. "
              + "Importing replaces what is here, after a backup.")
        }
      }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline).toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", systemImage: "checkmark") { dismiss() }
        }
      }
    }
    .task { if store.isSaved { access = await SystemNotices.shared.access() } }
    .onChange(of: access) { if access == .allowed { store.noticesReset = true } }
    .fileExporter(
      isPresented: $exporting, document: exported, contentType: .json,
      defaultFilename: "kronpal.json"
    ) { result in
      if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): picked = url
      case .failure(let error): store.errorMessage = error.localizedDescription
      }
    }
    .alert(
      "Replace everything in KronPal?",
      isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }, presenting: picked
    ) { url in
      Button("Import", role: .destructive) {
        do { try store.importFile(url) } catch { store.errorMessage = error.localizedDescription }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("“\($0.lastPathComponent)” takes the place of your projects, tasks and logged time.")
    }
  }

  private func connection(_ kind: SyncKind) -> Binding<Bool> {
    Binding { store.connected(kind) } set: { on in
      if on { Task { await store.connect(kind) } } else { store.disconnect(kind) }
    }
  }
  private func ask() async {
    // The demo must not ask for the real app.
    guard store.isSaved else { return }
    access = await SystemNotices.shared.request()
  }
  private func systemSettings(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(text).foregroundStyle(KP.urgent)
      Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    }.font(.footnote)
  }
  private func time(
    _ title: String, _ field: WritableKeyPath<Journal, Int>, in range: ClosedRange<Int>
  ) -> some View {
    Stepper(
      value: Binding { store.data[keyPath: field] } set: { store.data[keyPath: field] = $0 },
      in: range, step: 30
    ) {
      let minute = store.data[keyPath: field]
      LabeledContent(title, value: String(format: "%02d:%02d", minute / 60, minute % 60))
    }
  }
}

nonisolated struct ExportedPlan: FileDocument {
  static let readableContentTypes = [UTType.json]
  let data: Data
  init(data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
