import SwiftUI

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
  struct InlineTextField: NSViewRepresentable {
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
  struct InlineNotesField: NSViewRepresentable {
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
#endif
