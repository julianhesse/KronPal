import SwiftUI

/// The circle of a task, which ticks it off or reopens it.
struct CheckButton: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  /// Also says how many subtasks are done, where they are not in sight.
  var countsSteps = false
  let willToggle: () -> Void
  var body: some View {
    let ticked = store.ticked(task)
    let count = store.stepCount(of: task)
    let note =
      countsSteps ? count.map { ", \($0.done) of \($0.total) subtasks done" } ?? "" : ""
    Button {
      willToggle()
      store.toggleDone(task)
    } label: {
      DoneMark(done: ticked, color: store.color(task).ink, part: count?.part)
    }.buttonStyle(PressStyle()).help((ticked ? "Reopen" : "Complete") + note)
      .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title + note)
  }
}

/// Buttons at the end of a row, drawn over it so hovering never changes its width.
struct RowControls<Content: View>: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  let spacing: CGFloat
  @ViewBuilder let content: Content
  var body: some View {
    HStack(spacing: spacing) {
      if !task.done {
        Button {
          store.focus(on: task)
        } label: {
          Image(systemName: "play.fill")
        }.help("Start focus")
      }
      content
    }.foregroundStyle(.white).padding(.horizontal, 12).frame(maxHeight: .infinity)
      .background(
        task.done ? KP.surface : store.color(task).tint, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct TaskOptions<Actions: View>: View {
  @ViewBuilder let actions: Actions
  var body: some View {
    Menu {
      actions
    } label: {
      Image(systemName: "ellipsis")
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Task options")
  }
}

/// Goes into a `FlowLayout`. A click on a tag takes it away.
struct RemovableTags: View {
  @Binding var tags: [String]
  var body: some View {
    ForEach(tags, id: \.self) { tag in
      Button {
        tags.removeAll { $0 == tag }
      } label: {
        TagChip(name: tag, icon: "xmark")
      }.buttonStyle(.plain).help("Remove tag").accessibilityLabel("Remove tag " + tag)
    }
  }
}

extension View {
  /// The outline of a text field, green while typing in it.
  func inputBox(active: Bool) -> some View {
    overlay {
      RoundedRectangle(cornerRadius: 10).strokeBorder(active ? KP.focus : KP.control)
    }
  }
}
