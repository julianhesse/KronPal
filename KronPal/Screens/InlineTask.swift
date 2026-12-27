import SwiftUI

/// A task while it is edited: a line each for title, notes and tags, with buttons for the rest.
struct InlineTaskRow: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  @Binding var edit: InlineEdit
  let perform: (InlineCommand, NSRange?) -> Void
  let close: (_ save: Bool) -> Void
  let end: () -> Void

  private var hue: Tone { store.color(task) }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Button {
        end()
        store.toggleDone(task)
      } label: {
        DoneMark(done: store.ticked(task), color: hue.ink, part: store.stepCount(of: task)?.part)
      }.buttonStyle(PressStyle()).disabled(task.id == store.draftID)
        .help(store.ticked(task) ? "Reopen" : "Complete")
        .accessibilityLabel((store.ticked(task) ? "Reopen " : "Complete ") + task.title)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          if task.important { ImportantMark() }
          title
        }.frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        notes.font(.system(size: 13))
        tags.font(.system(size: 13))
        TaskChips(task: task, edit: $edit, close: close, end: end).padding(.top, 2)
      }
    }.taskCard(hue)
      .overlay {
        RoundedRectangle(cornerRadius: 10).stroke(hue.ink).allowsHitTesting(false)
      }
      // Its list may be turned on while the title is being typed.
      .onChange(of: store.isSyncedReminder(task), initial: true) { _, isSynced in
        if isSynced, edit.line == .title { edit.line = .notes }
      }
      #if os(macOS)
        .background(ClickAway(paused: edit.draft != nil, action: end))
      #endif
  }

  @ViewBuilder private var title: some View {
    if store.isSyncedReminder(task) {
      Text(task.title).help("Change the title in Apple Reminders")
    } else {
      #if os(macOS)
        InlineTextField(
          line: .title, prompt: "New task", size: 14, text: $edit.title, input: input)
      #else
        TextField("New task", text: $edit.title).textFieldStyle(.plain)
          .onSubmit { perform(.next, nil) }
      #endif
    }
  }
  @ViewBuilder private var notes: some View {
    #if os(macOS)
      InlineNotesField(text: $edit.notes, input: input)
        .overlay(alignment: .topLeading) {
          if edit.notes.isEmpty {
            Text("Notes").opacity(0.7).allowsHitTesting(false).accessibilityHidden(true)
          }
        }
    #else
      TextField("Notes", text: $edit.notes, axis: .vertical).textFieldStyle(.plain)
    #endif
  }
  private var tags: some View {
    VStack(alignment: .leading, spacing: 6) {
      FlowLayout {
        ForEach(edit.tags, id: \.self) { tag in
          Button {
            edit.tags.removeAll { $0 == tag }
          } label: {
            TagChip(name: tag, icon: "xmark")
          }.buttonStyle(.plain).help("Remove tag").accessibilityLabel("Remove tag " + tag)
        }
        #if os(macOS)
          InlineTextField(
            line: .tags, prompt: edit.tags.isEmpty ? "Tags" : "Add tag", size: 13,
            text: $edit.newTag, input: input, command: tagCommand
          ).frame(width: 140, height: edit.tags.isEmpty ? 18 : 24)
            .onChange(of: edit.newTag) { if edit.newTag.contains(",") { addTag() } }
        #else
          TextField("Tags", text: $edit.newTag).textFieldStyle(.plain).frame(width: 140)
            .onSubmit(addTag)
        #endif
      }
      if edit.line == .tags {
        TagIdeas(tags: edit.tags, typed: edit.newTag) {
          edit.newTag = ""
          edit.tags = store.known(edit.tags + [$0])
        }
      }
    }
  }
  private func addTag() {
    edit.tags = store.known(edit.tags + Tag.split(edit.newTag))
    edit.newTag = ""
  }
  #if os(macOS)
    private var input: InlineInput {
      InlineInput(
        task: task.id, edit: $edit, color: NSColor(hue.ink), perform: perform, end: end)
    }
    /// Return adds the tag that was typed, and Backspace in an empty field takes the last one away.
    private func tagCommand(_ command: InlineCommand) -> Bool {
      switch command {
      case .next where !edit.newTag.isEmpty: addTag()
      case .erase: if !edit.tags.isEmpty { edit.tags.removeLast() }
      default: return false
      }
      return true
    }
  #endif
}

/// A selected task with its notes and tags, and the same buttons as while it is edited.
struct SelectedTaskRow<Options: View>: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  /// For example the time left, once some was spent.
  let trailing: String?
  let willToggle: () -> Void
  let edit: () -> Void
  let deselect: () -> Void
  @ViewBuilder let options: Options
  /// Only holds what the editor for the time changes.
  @State private var state: InlineEdit

  init(
    task: WorkItem, trailing: String?, willToggle: @escaping () -> Void,
    edit: @escaping () -> Void, deselect: @escaping () -> Void,
    @ViewBuilder options: () -> Options
  ) {
    self.task = task
    self.trailing = trailing
    self.willToggle = willToggle
    self.edit = edit
    self.deselect = deselect
    self.options = options()
    _state = State(initialValue: InlineEdit(task))
  }

  var body: some View {
    let ticked = store.ticked(task)
    let hue = store.color(task)
    HStack(alignment: .top, spacing: 10) {
      Button {
        willToggle()
        store.toggleDone(task)
      } label: {
        DoneMark(done: ticked, color: hue.ink, part: store.stepCount(of: task)?.part)
      }.buttonStyle(PressStyle()).help(ticked ? "Reopen" : "Complete")
        .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          if task.important { ImportantMark() }
          Text(task.title).lineLimit(1).accessibilityAddTraits(.isSelected)
        }.frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        if !task.notes.isEmpty {
          LinkedText(task.notes).font(.system(size: 13)).lineLimit(12)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !task.tags.isEmpty {
          // Not as chips, which would look like more buttons.
          Text(task.tags.map { "#" + $0 }.joined(separator: "  ")).font(.system(size: 13))
            .opacity(0.75).fixedSize(horizontal: false, vertical: true)
        }
        // Nothing is left to plan once it is done.
        if !task.done {
          TaskChips(task: task, edit: $state, close: close, end: {}).padding(.top, 2)
        }
      }
      if let trailing { Text(trailing).fixedSize() }
      options
    }.taskCard(hue, done: task.done)
      .finishesEditing(isDetail: true) { close(save: true) }
      #if os(macOS)
        .background(
          ClickAway(paused: state.draft != nil, action: deselect, doubleClick: edit))
      #endif
  }
  private func close(save: Bool) {
    guard let draft = state.draft else { return }
    state.draft = nil
    if save { draft.save(in: store) }
  }
}
extension View {
  /// The look of a row that shows more than its title.
  fileprivate func taskCard(_ hue: Tone, done: Bool = false) -> some View {
    font(.system(size: 14)).foregroundStyle(done ? KP.secondary : hue.ink)
      .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 9)
      .background(done ? KP.surface : hue.tint, in: RoundedRectangle(cornerRadius: 10))
  }
}

/// Buttons to plan, estimate, move and start a task.
private struct TaskChips: View {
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

#if os(macOS)
  /// What the fields of a row have in common.
  struct InlineInput {
    let task: UUID
    @Binding var edit: InlineEdit
    let color: NSColor
    let perform: (InlineCommand, NSRange?) -> Void
    let end: () -> Void
    /// A popover has the focus for now. The field takes it back afterwards.
    var paused: Bool { edit.draft != nil }
    func isActive(_ line: TaskLine) -> Bool { !paused && edit.line == line }
    /// The cursor was put here with a click.
    func entered(_ line: TaskLine) { if edit.line != line { edit.line = line } }
  }
  /// Which line of which task has the cursor.
  struct InlinePlace {
    let task: UUID?
    let line: TaskLine
    init?(_ responder: NSResponder?) {
      if let notes = responder as? InlineNotesInput {
        (task, line) = (notes.task, .notes)
      } else if let field = (responder as? NSTextView)?.delegate as? InlineTextInput {
        (task, line) = (field.task, field.line)
      } else {
        return nil
      }
    }
  }
  extension InlineCommand {
    /// Keys that mean the same in every line.
    fileprivate init?(_ selector: Selector) {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        self = NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .line : .next
      case #selector(NSResponder.insertTab(_:)): self = .line
      case #selector(NSResponder.insertBacktab(_:)): self = .lineBack
      case #selector(NSResponder.cancelOperation(_:)): self = .cancel
      default: return nil
      }
    }
  }

  final class InlineTextInput: NSTextField {
    var task: UUID?
    var line = TaskLine.title
    var caret: NSRange?
    var isActive = false
    var entered: () -> Void = {}
    override func becomeFirstResponder() -> Bool {
      let accepts = super.becomeFirstResponder()
      if accepts { entered() }
      return accepts
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if isActive { focus() }
    }
    func focus() {
      guard let window, currentEditor() != nil || window.makeFirstResponder(self) else { return }
      // Focusing selects everything, and the next key would replace the title.
      let length = (stringValue as NSString).length
      let end = NSRange(location: length, length: 0)
      currentEditor()?.selectedRange = caret.flatMap { NSMaxRange($0) <= length ? $0 : nil } ?? end
    }
  }
  /// A plain text field that hands over the keys an outline needs. Being a real AppKit field, it
  /// leaves Return and Tab to input methods while they are composing.
  private struct InlineTextField: NSViewRepresentable {
    let line: TaskLine
    let prompt: String
    let size: CGFloat
    @Binding var text: String
    let input: InlineInput
    /// Handles a key in this field only. True if it did.
    var command: (InlineCommand) -> Bool = { _ in false }

    final class Coordinator: NSObject, NSTextFieldDelegate {
      var parent: InlineTextField
      var alive = true
      init(_ parent: InlineTextField) { self.parent = parent }

      func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        parent.text = field.stringValue
        // The row may be about to move, and typing goes on in its next field.
        if parent.line == .title, parent.input.edit.caret != nil {
          parent.input.edit.caret = field.currentEditor()?.selectedRange
        }
      }
      func controlTextDidEndEditing(_ note: Notification) {
        let window = (note.object as? NSView)?.window
        // Also sent when the row moves and its field is replaced, or for another line of the same
        // task. Only a real loss of focus counts.
        Task { @MainActor in
          if self.alive, !self.parent.input.paused,
            InlinePlace(window?.firstResponder)?.task != self.parent.input.task
          {
            self.parent.input.end()
          }
        }
      }
      func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
      ) -> Bool {
        let command: InlineCommand
        switch selector {
        case #selector(NSResponder.insertTab(_:)) where parent.line == .title: command = .indent
        case #selector(NSResponder.insertBacktab(_:)) where parent.line == .title:
          command = .outdent
        case #selector(NSResponder.moveUp(_:)): command = .up
        case #selector(NSResponder.moveDown(_:)): command = .down
        case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty:
          command = .erase
        default:
          guard let shared = InlineCommand(selector) else { return false }
          command = shared
        }
        if !parent.command(command) { parent.input.perform(command, textView.selectedRange()) }
        return true
      }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> InlineTextInput {
      let field = InlineTextInput()
      field.stringValue = text
      field.caret = line == .title ? input.edit.caret : nil
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.font = .systemFont(ofSize: size)
      field.cell?.usesSingleLineMode = true
      field.cell?.isScrollable = true
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      field.setAccessibilityLabel(line == .title ? "Title" : "Add tag")
      field.delegate = context.coordinator
      field.isActive = input.isActive(line)
      update(field)
      return field
    }
    func updateNSView(_ field: InlineTextInput, context: Context) {
      context.coordinator.parent = self
      let isActive = input.isActive(line)
      let takesOver = isActive && !field.isActive
      field.isActive = isActive
      if takesOver {
        field.caret = nil
        // A click has put the cursor in its place already.
        if field.currentEditor() == nil { Task { @MainActor in field.focus() } }
      }
      update(field)
    }
    private func update(_ field: InlineTextInput) {
      (field.task, field.line) = (input.task, line)
      field.entered = { input.entered(line) }
      if field.stringValue != text { field.stringValue = text }
      if field.textColor != input.color {
        field.textColor = input.color
        field.placeholderAttributedString = nil
      }
      if field.placeholderAttributedString?.string != prompt {
        field.placeholderAttributedString = NSAttributedString(
          string: prompt,
          attributes: [
            .foregroundColor: input.color.withAlphaComponent(0.5),
            .font: NSFont.systemFont(ofSize: size),
          ])
      }
    }
    static func dismantleNSView(_ field: InlineTextInput, coordinator: Coordinator) {
      coordinator.alive = false
    }
  }

  final class InlineNotesInput: NSTextView {
    var task: UUID?
    var isActive = false
    var entered: () -> Void = {}
    var left: () -> Void = {}
    override func becomeFirstResponder() -> Bool {
      let accepts = super.becomeFirstResponder()
      if accepts { entered() }
      return accepts
    }
    override func resignFirstResponder() -> Bool {
      let accepts = super.resignFirstResponder()
      if accepts { left() }
      return accepts
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if isActive { focus() }
    }
    func focus() {
      guard let window, window.firstResponder !== self, window.makeFirstResponder(self) else {
        return
      }
      setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }
  }
  /// Notes as they are typed in a row. Return starts a new line, so Shift-Return goes on.
  private struct InlineNotesField: NSViewRepresentable {
    @Binding var text: String
    let input: InlineInput
    private static let font = NSFont.systemFont(ofSize: 13)

    final class Coordinator: NSObject, NSTextViewDelegate {
      var parent: InlineNotesField
      var alive = true
      /// The one of the window would outlive this view.
      let undo = UndoManager()
      init(_ parent: InlineNotesField) { self.parent = parent }
      func undoManager(for view: NSTextView) -> UndoManager? { undo }
      func textDidChange(_ note: Notification) {
        if let view = note.object as? NSTextView { parent.text = view.string }
      }
      func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let command = InlineCommand(selector), command != .next else { return false }
        parent.input.perform(command, nil)
        return true
      }
      func left(_ window: NSWindow?) {
        Task { @MainActor in
          if self.alive, !self.parent.input.paused,
            InlinePlace(window?.firstResponder)?.task != self.parent.input.task
          {
            self.parent.input.end()
          }
        }
      }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> InlineNotesInput {
      let view = InlineNotesInput()
      view.string = text
      view.isRichText = false
      view.allowsUndo = true
      view.drawsBackground = false
      view.font = Self.font
      view.textContainerInset = .zero
      view.textContainer?.lineFragmentPadding = 0
      view.textContainer?.widthTracksTextView = true
      view.setAccessibilityLabel("Notes")
      view.delegate = context.coordinator
      view.isActive = input.isActive(.notes)
      let coordinator = context.coordinator
      view.left = { [weak view] in coordinator.left(view?.window) }
      update(view)
      return view
    }
    func updateNSView(_ view: InlineNotesInput, context: Context) {
      context.coordinator.parent = self
      let isActive = input.isActive(.notes)
      if isActive, !view.isActive { Task { @MainActor in view.focus() } }
      view.isActive = isActive
      update(view)
    }
    private func update(_ view: InlineNotesInput) {
      view.task = input.task
      view.entered = { input.entered(.notes) }
      if view.string != text { view.string = text }
      if view.textColor != input.color {
        view.textColor = input.color
        view.insertionPointColor = input.color
      }
    }
    func sizeThatFits(_ size: ProposedViewSize, nsView: InlineNotesInput, context: Context)
      -> CGSize?
    {
      let width = size.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 300
      // A line break at the end has a line of its own, which needs something in it to count.
      let box = NSAttributedString(string: text + " ", attributes: [.font: Self.font]).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return CGSize(width: width, height: max(18, ceil(box.height)))
    }
    static func dismantleNSView(_ view: InlineNotesInput, coordinator: Coordinator) {
      coordinator.alive = false
    }
  }

  /// Notices clicks elsewhere in the window, which most controls do not turn into a loss of focus.
  private struct ClickAway: NSViewRepresentable {
    /// While a popover is open, a click only closes that.
    let paused: Bool
    let action: () -> Void
    /// Runs when the click that brought up this row turns out to be a double click.
    var doubleClick: (() -> Void)?
    final class Area: NSView {
      var action: () -> Void = {}
      var doubleClick: (() -> Void)?
      private var monitor: Any?
      private var began: TimeInterval = 0
      var paused = false {
        didSet { if oldValue, !paused { resumed = ProcessInfo.processInfo.systemUptime } }
      }
      private var resumed: TimeInterval = 0
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        began = ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
          [weak self] in self?.filter($0) ?? $0
        }
      }
      private func filter(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        if let doubleClick, event.clickCount == 2,
          event.timestamp - began < NSEvent.doubleClickInterval
        {
          // Rows may have moved since the first click, so it counts wherever it lands.
          if event.type == .leftMouseUp { Task { @MainActor in doubleClick() } }
          return nil
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
          // The end of a double click that opened this row must not press what appeared below it.
          let early = event.timestamp - began < NSEvent.doubleClickInterval
          return early && event.clickCount > 1 ? nil : event
        }
        // After the click has done its work, because closing moves the rows below.
        let closesPopover = paused || ProcessInfo.processInfo.systemUptime - resumed < 0.3
        if event.type == .leftMouseUp, !closesPopover { Task { @MainActor [action] in action() } }
        return event
      }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {
      view.action = action
      view.doubleClick = doubleClick
      view.paused = paused
    }
  }
#endif
