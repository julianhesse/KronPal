import SwiftUI

struct TaskRow: View {
  @Environment(Store.self) var store
  var task: WorkItem
  var subtitle: String? = nil
  var trailing: String? = nil
  var willToggle: () -> Void = {}
  /// Shows a button to focus on this task.
  var start: (() -> Void)?
  var body: some View {
    let hue = store.color(task)
    let habit = store.habit(task)
    HStack(spacing: 10) {
      CheckButton(task: task, countsSteps: true, willToggle: willToggle)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          if task.important { ImportantMark() }
          Text(task.title).lineLimit(1).layoutPriority(1)
          TaskMarks(task: task)
        }
        if let subtitle {
          Text(subtitle).font(.system(size: 12)).foregroundStyle(
            store.overdue(task) ? KP.urgent : hue.ink
          ).lineLimit(1)
        }
      }
      Spacer(minLength: 2)
      if let habit { HealthBar(habit: habit).help(store.dueLabel(habit)) }
      Text(trailing ?? KP.duration(task.minutes)).lineLimit(1)
      if let start, !task.done {
        Button(action: start) {
          HStack(spacing: 5) {
            Image(systemName: "play.fill").font(.system(size: 9))
            Text("Start")
          }.font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
            .padding(.horizontal, 10).frame(height: 26).background(KP.focus, in: Capsule())
        }.buttonStyle(PressStyle()).help("Start this task now")
          .accessibilityLabel("Start " + task.title)
      }
    }.font(.system(size: 14)).padding(.horizontal, 11).frame(height: subtitle == nil ? 32 : 47)
      .foregroundStyle(task.done ? KP.secondary : hue.ink).background(
        task.done ? KP.surface : hue.tint, in: RoundedRectangle(cornerRadius: 10)
      ).animation(.easeOut(duration: 0.3), value: task.done)
  }
}
struct NoteRow: View {
  @Environment(Store.self) var store
  var note: Note
  @State private var hover = false
  /// The text being edited, nil while the note is only shown.
  @State private var draft: String?
  @FocusState private var writing: Bool
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Button(action: edit) {
        Image(systemName: "pencil").foregroundStyle(draft == nil ? KP.secondary : KP.focus)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).help("Edit note").accessibilityLabel("Edit note")
      if draft != nil {
        TextField(
          "Note", text: Binding(get: { draft ?? "" }, set: { if draft != nil { draft = $0 } }),
          axis: .vertical
        ).textFieldStyle(.plain).focused($writing).onAppear { writing = true }
          .onSubmit(save)
          .onChange(of: writing) { if !writing { save() } }
          #if os(macOS)
            .onExitCommand { draft = nil }
          #endif
      } else {
        LinkedText(note.text).fixedSize(horizontal: false, vertical: true)
          .onTapGesture(count: 2, perform: edit)
      }
      Spacer(minLength: 0)
      if hover && draft == nil {
        Button {
          delete()
        } label: {
          Image(systemName: "trash")
        }.buttonStyle(.plain).help("Delete note")
      }
    }.font(.system(size: 14)).padding(11).background(
      KP.raised, in: RoundedRectangle(cornerRadius: 10)
    ).overlay {
      if draft != nil { RoundedRectangle(cornerRadius: 10).strokeBorder(KP.focus) }
    }.finishesEditing(save).onHover { hover = $0 }.contextMenu {
      Button("Edit", action: edit)
      Button("Delete") { delete() }
    }
  }
  private func delete() {
    withAnimation(KP.motion(.smooth(duration: 0.25))) { store.deleteNote(note) }
  }
  private func edit() { if draft == nil { draft = note.text } }
  /// Runs on Return and when the field loses focus. An emptied note keeps its old text.
  private func save() {
    guard let draft else { return }
    self.draft = nil
    store.editNote(note, draft)
  }
}

/// A list that scrolls with its scroll bar in the page margin, so the bar never covers the rows.
struct MarginScroll<Content: View>: View {
  /// The empty space to the right of the list.
  let margin: CGFloat
  @ViewBuilder let content: Content
  var body: some View {
    ScrollView { content.padding(.trailing, margin) }.padding(.trailing, -margin)
  }
}
