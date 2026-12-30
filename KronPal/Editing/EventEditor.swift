import SwiftUI

/// What the popover of an editor shows. A new task can turn into an event or
/// time for a project, and back, while it is open.
struct EditorPopover: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  let place: TaskEditor.Anchor
  /// Stays the same while the popover closes, when the editor is empty already.
  @State var kind: TaskEditor.Kind
  var body: some View {
    Group {
      switch kind {
      case .event:
        EventEditor(place: place, draft: editor.event ?? EventDraft(start: store.minute, in: store))
      case .task:
        TaskPopover(place: place, draft: editor.draft ?? TaskDraft(start: store.minute))
      case .project:
        ProjectTimeEditor(place: place, draft: editor.draft ?? TaskDraft(start: store.minute))
      }
    }
    .onChange(of: editor.kind) { update() }
    .onChange(of: editor.openings) { update() }
  }
  private func update() {
    if editor.anchor == place, editor.isOpen { kind = editor.kind }
  }
}

/// Switches what a new entry becomes. Events need a calendar, and time for a project needs one.
struct EntryKind: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  var body: some View {
    let events = !store.writableCalendars.isEmpty
    let projects = !store.activeProjects.isEmpty
    if editor.offersKinds, events || projects {
      Picker(
        "Kind",
        selection: Binding(
          get: { editor.kind },
          set: {
            switch $0 {
            case .task: editor.makeTask()
            case .event: editor.makeEvent(in: store)
            case .project: editor.makeProject(in: store)
            }
          })
      ) {
        Text("Task").tag(TaskEditor.Kind.task)
        if events { Text("Event").tag(TaskEditor.Kind.event) }
        if projects { Text("Project").tag(TaskEditor.Kind.project) }
      }.pickerStyle(.segmented).labelsHidden()
    }
  }
}

/// Changes an event. Everything is saved when the popover closes, as with tasks.
struct EventEditor: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  let place: TaskEditor.Anchor
  @State var draft: EventDraft
  @FocusState private var line: TaskLine?
  @State private var titleSelection: TextSelection?

  var body: some View {
    let original = draft.original
    let hue = store.source(draft.calendarID).map(store.tone) ?? Hue.purple.tone
    VStack(alignment: .leading, spacing: 10) {
      if original == nil { EntryKind() }
      HStack(spacing: 10) {
        Capsule().fill(hue.ink).frame(width: 4)
        TextField("New event", text: $draft.title, selection: $titleSelection, axis: .vertical)
          .textFieldStyle(.plain).lineLimit(1...4).focused($line, equals: .title)
          .onSubmit { editor.close(in: store) }
          .onKeyPress(.return) {
            editor.close(in: store)
            return .handled
          }
          .padding(.vertical, 10)
      }.font(.system(size: 17, weight: .semibold))
        .fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      if let call = original?.call { CallButton(url: call) }
      VStack(spacing: 8) {
        times
        Divider()
        HStack {
          Text("Repeat")
          Spacer()
          if let repeats = original?.details?.repeats {
            Text(repeats.name).foregroundStyle(.secondary)
          } else {
            Picker("Repeat", selection: $draft.repeats) {
              Text("Never").tag(EventRepeat?.none)
              Divider()
              ForEach(EventRepeat.choices, id: \.self) { Text($0.name).tag(EventRepeat?.some($0)) }
            }.labelsHidden().fixedSize()
          }
        }
      }.padding(.vertical, 10).modifier(PopoverCard())
      VStack(spacing: 8) {
        HStack {
          Text("Calendar")
          Spacer()
          // One time of a repeating event cannot be in another calendar than the others.
          if original?.details?.repeats != nil {
            Text(store.source(draft.calendarID)?.title ?? "").foregroundStyle(.secondary)
              .lineLimit(1).truncationMode(.middle)
          } else {
            calendarMenu
          }
        }
        Divider()
        HStack {
          Text("Alert on all devices")
          Spacer()
          Picker("Alert", selection: $draft.alert) {
            Text("None").tag(Int?.none)
            Divider()
            ForEach(alerts, id: \.self) {
              Text($0 == 0 ? "At the start" : leadName($0) + " before").tag(Int?.some($0))
            }
          }.labelsHidden().fixedSize()
        }.help("Apple Calendar shows it, also on your iPhone")
        Divider()
        TextField("Location or video link", text: $draft.location, axis: .vertical)
          .textFieldStyle(.plain).lineLimit(1...3)
        Divider()
        NotesField(text: $draft.notes, line: $line)
      }.padding(.vertical, 10).modifier(PopoverCard())
      HStack {
        if let original {
          Button("Delete", role: .destructive) {
            editor.close(in: store, save: false)
            editor.deselect()
            store.delete(original)
          }.keyboardShortcut("d").help("Delete event (⌘D)")
          Spacer()
          Button("Done") { editor.close(in: store) }.buttonStyle(FocusButtonStyle())
        } else {
          Button("Cancel") { editor.close(in: store, save: false) }
            .keyboardShortcut("d").help("Drop this event (⌘D)")
          Spacer()
          Button("Add event") { editor.close(in: store) }.disabled(draft.name.isEmpty)
            .buttonStyle(FocusButtonStyle())
        }
      }
    }.font(.system(size: 13)).padding(14).frame(width: 320)
      // Otherwise the popover keeps its height when the text grows, and squeezes the notes.
      .fixedSize(horizontal: false, vertical: true)
      #if os(macOS)
        .onExitCommand { editor.escape(in: store) }
      #endif
      .onChange(of: editor.openings) {
        if editor.anchor == place, let current = editor.event { draft = current }
      }
      .onChange(of: draft) { if editor.event != nil { editor.event = draft } }
      .onAppear {
        if draft.original == nil { line = .title }
      }
      .continuesTitle(draft.original == nil ? draft.title : "", $titleSelection, line: line)
  }
  /// A menu and not a picker, which would be as wide as the longest name of any calendar.
  private var calendarMenu: some View {
    let calendars = store.writableCalendars
    let accounts = calendars.map(\.account).reduce(into: [String]()) {
      if !$0.contains($1) { $0.append($1) }
    }
    return Menu {
      Picker("Calendar", selection: $draft.calendarID) {
        ForEach(accounts, id: \.self) { account in
          // Calendars of different accounts often have the same name.
          Section(account) {
            ForEach(calendars.filter { $0.account == account }) {
              Text($0.title).tag(String?.some($0.id))
            }
          }
        }
      }.pickerStyle(.inline).labelsHidden()
    } label: {
      Text(store.source(draft.calendarID)?.title ?? "Choose").lineLimit(1).truncationMode(.middle)
    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 210, alignment: .trailing)
      .accessibilityLabel("Calendar")
  }
  private func leadName(_ minutes: Int) -> String {
    for (length, name) in [(10080, "week"), (1440, "day")]
    where minutes > 0 && minutes.isMultiple(of: length) {
      return "\(minutes / length) \(name)\(minutes == length ? "" : "s")"
    }
    return KP.duration(minutes)
  }
  /// Also the one from Apple Calendar, which can be any time.
  private var alerts: [Int] {
    Set(Store.eventLeads + [1440, draft.alert, draft.original?.details?.alerts?.first].compactMap { $0 })
      .sorted()
  }
  @ViewBuilder private var times: some View {
    let parts: DatePickerComponents = draft.allDay ? .date : [.date, .hourAndMinute]
    HStack {
      Toggle(
        "All day",
        isOn: Binding(get: { draft.allDay }, set: { draft.setAllDay($0, in: store) }))
      Spacer()
    }
    HStack {
      Text("Starts")
      Spacer()
      DatePicker("Starts", selection: $draft.start, displayedComponents: parts).labelsHidden()
    }
    HStack {
      Text("Ends")
      Spacer()
      DatePicker(
        "Ends",
        selection: Binding(
          get: { draft.allDay ? draft.lastDay(store.calendar) : draft.end },
          set: { draft.setEnd($0, calendar: store.calendar) }),
        in: (draft.allDay ? store.day(0, from: draft.start) : draft.start)...,
        displayedComponents: parts
      ).labelsHidden()
    }
  }
}

extension View {
  /// Puts the cursor behind a title that is there already when a new entry switches its kind.
  /// Focusing selects it, and the next key would replace it.
  func continuesTitle(
    _ title: String, _ selection: Binding<TextSelection?>, line: TaskLine?
  ) -> some View {
    modifier(ContinuesTitle(title: title, selection: selection, line: line))
  }
}
private struct ContinuesTitle: ViewModifier {
  let title: String
  @Binding var selection: TextSelection?
  let line: TaskLine?
  @State private var placed = false
  func body(content: Content) -> some View {
    content.onChange(of: line) {
      guard line == .title, !placed else { return }
      placed = true
      guard !title.isEmpty else { return }
      Task { selection = TextSelection(insertionPoint: title.endIndex) }
    }
  }
}

struct CallButton: View {
  @Environment(\.openURL) private var openURL
  let url: URL
  var body: some View {
    Button {
      openURL(url)
    } label: {
      Label("Join video call", systemImage: "video.fill").frame(maxWidth: .infinity)
    }.buttonStyle(FocusButtonStyle()).help(url.absoluteString)
  }
}

/// Asks which times of a repeating event a change is for, and before undo removes them.
struct EventQuestion: ViewModifier {
  @Environment(Store.self) private var store
  func body(content: Content) -> some View {
    let isDeletion = store.eventQuestion.map { $0.after == nil } == true
    content.confirmationDialog(
      isDeletion ? "Delete a repeating event?" : "Change a repeating event?",
      isPresented: Binding(
        get: { store.eventQuestion != nil }, set: { if !$0 { store.eventQuestion = nil } }),
      presenting: store.eventQuestion
    ) { _ in
      Button(isDeletion ? "Delete only this event" : "Only this event") {
        store.answerEventQuestion(future: false)
      }
      Button(
        isDeletion ? "Delete all future events" : "All future events",
        role: isDeletion ? .destructive : nil
      ) { store.answerEventQuestion(future: true) }
      Button("Cancel", role: .cancel) { store.eventQuestion = nil }
    } message: { change in
      Text(
        "“\(change.before?.title ?? "")” repeats. A change to all future events includes this one "
          + "and cannot be undone.")
    }
    .confirmationDialog(
      "Undo a repeating event?",
      isPresented: Binding(
        get: { store.seriesUndo != nil }, set: { if !$0 { store.seriesUndo = nil } }),
      presenting: store.seriesUndo
    ) { change in
      Button(
        change.before == nil ? "Delete all its events" : "Delete all later events",
        role: .destructive
      ) { store.confirmSeriesUndo() }
      Button("Cancel", role: .cancel) { store.seriesUndo = nil }
    } message: { change in
      Text(
        "This also deletes later events of “\(change.after?.title ?? "")” that you changed in Apple "
          + "Calendar.")
    }
  }
}
