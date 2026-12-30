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
