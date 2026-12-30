import SwiftUI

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
  func taskCard(_ hue: Tone, done: Bool = false) -> some View {
    font(.system(size: 14)).foregroundStyle(done ? KP.secondary : hue.ink)
      .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 9)
      .background(done ? KP.surface : hue.tint, in: RoundedRectangle(cornerRadius: 10))
  }
}
