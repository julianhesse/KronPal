import SwiftUI

/// Puts views next to each other and continues on the next line when there is no room left.
struct FlowLayout: Layout {
  var spacing: CGFloat = 6
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let frames = arrange(subviews, width: bounds.width).frames
    for (view, frame) in zip(subviews, frames) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }
  private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
    var frames: [CGRect] = []
    var (x, y, line, widest) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    for view in subviews {
      var size = view.sizeThatFits(.unspecified)
      size.width = min(size.width, width)
      if x > 0, x + size.width > width {
        x = 0
        y += line + spacing
        line = 0
      }
      frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      x += size.width + spacing
      line = max(line, size.height)
      widest = max(widest, x - spacing)
    }
    return (frames, CGSize(width: widest, height: y + line))
  }
}

/// What a row shows besides the title. The title comes first, so tags only appear if they fit.
struct TaskMarks: View {
  let task: WorkItem
  var body: some View {
    if !task.notes.isEmpty || !task.tags.isEmpty {
      ViewThatFits(in: .horizontal) {
        marks(tags: task.tags.count)
        if task.tags.count > 1 { marks(tags: 1) }
        marks(tags: 0)
        Color.clear.frame(width: 0, height: 0)
      }
    }
  }
  private func marks(tags count: Int) -> some View {
    let tags = task.tags.prefix(count).map { "#" + $0 }.joined(separator: "  ")
    let more = count > 0 && task.tags.count > count ? " +\(task.tags.count - count)" : ""
    return HStack(spacing: 6) {
      if !task.notes.isEmpty {
        Image(systemName: "note.text").font(.system(size: 11)).accessibilityLabel("Has notes")
      }
      if count > 0 { Text(tags + more).font(.system(size: 12)) }
    }.lineLimit(1).fixedSize().opacity(0.75)
  }
}
struct ImportantMark: View {
  var body: some View {
    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(KP.warning)
      .accessibilityLabel("Important").help("Important")
  }
}
struct ImportantButton: View {
  @Binding var important: Bool
  var body: some View {
    Button {
      important.toggle()
    } label: {
      Image(systemName: important ? "star.fill" : "star").font(.system(size: 14))
        .foregroundStyle(important ? AnyShapeStyle(KP.warning) : AnyShapeStyle(.secondary))
        .frame(width: 22, height: 22).contentShape(Rectangle())
    }.buttonStyle(.plain).help(important ? "Not important" : "Mark as important")
      .accessibilityLabel("Important").accessibilityAddTraits(important ? .isSelected : [])
  }
}

struct TagChip: View {
  let name: String
  var count: Int?
  var icon: String?
  var isOn = false
  var body: some View {
    HStack(spacing: 5) {
      Text("#" + name).lineLimit(1)
      if let count { Text("\(count)").opacity(0.6) }
      if let icon { Image(systemName: icon).font(.system(size: 9, weight: .semibold)) }
    }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 24)
      .foregroundStyle(isOn ? .black : .primary)
      .background(isOn ? AnyShapeStyle(KP.focus) : AnyShapeStyle(.quaternary), in: Capsule())
      .contentShape(Capsule())
  }
}

/// The tags of a task, with a field for more.
struct TagField: View {
  @Environment(Store.self) private var store
  @Binding var tags: [String]
  /// What is being typed. Whoever saves the tags has to include it.
  @Binding var typed: String
  let line: FocusState<TaskLine?>.Binding

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      FlowLayout {
        ForEach(tags, id: \.self) { tag in
          Button {
            tags.removeAll { $0 == tag }
          } label: {
            TagChip(name: tag, icon: "xmark")
          }.buttonStyle(.plain).help("Remove tag").accessibilityLabel("Remove tag " + tag)
        }
        TextField(
          "Add tag", text: $typed, prompt: Text(tags.isEmpty ? "Tags" : "Add tag")
        ).textFieldStyle(.plain).focused(line, equals: .tags)
          .frame(width: 110, height: tags.isEmpty ? 18 : 24)
          .onSubmit(add)
          // Like in the notes, the first Escape only leaves the field.
          .onKeyPress(.escape) {
            line.wrappedValue = nil
            return .handled
          }
          .onChange(of: typed) { if typed.contains(",") { add() } }
      }
      if line.wrappedValue == .tags {
        TagIdeas(tags: tags, typed: typed) {
          typed = ""
          tags = store.known(tags + [$0])
        }
      }
    }
  }
  private func add() {
    tags = store.known(tags + Tag.split(typed))
    typed = ""
    line.wrappedValue = .tags
  }
}
/// Tags to pick from: those used most, or those that go on like what is being typed.
struct TagIdeas: View {
  @Environment(Store.self) private var store
  let tags: [String]
  let typed: String
  let pick: (String) -> Void
  var body: some View {
    let used = Set(tags.map(Tag.key))
    let start = Tag.key(Tag.clean(typed) ?? "")
    let ideas = store.tags.filter {
      !used.contains($0.id) && $0.id.hasPrefix(start) && $0.id != start
    }.sorted { $0.open > $1.open }.prefix(5).map(\.name)
    if !ideas.isEmpty {
      FlowLayout {
        ForEach(ideas, id: \.self) { idea in
          Button {
            pick(idea)
          } label: {
            TagChip(name: idea, icon: "plus").opacity(0.7)
          }.buttonStyle(.plain).help("Add tag").accessibilityLabel("Add tag " + idea)
        }
      }
    }
  }
}

/// Plain text with line breaks. It grows with what is written, up to a point.
struct NotesField: View {
  @Binding var text: String
  let line: FocusState<TaskLine?>.Binding

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(text + " ").frame(maxWidth: .infinity, alignment: .topLeading).padding(.horizontal, 5)
        .hidden().frame(minHeight: 18, maxHeight: 150, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topLeading) {
          TextEditor(text: $text).scrollContentBackground(.hidden).focused(line, equals: .notes)
            .accessibilityLabel("Notes")
            // Leaves only the field at first, as text takes longer to write than a title.
            .onKeyPress(.escape) {
              line.wrappedValue = nil
              return .handled
            }
        }
        .overlay(alignment: .topLeading) {
          if text.isEmpty {
            Text("Notes").foregroundStyle(.tertiary).padding(.leading, 5)
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }.padding(.horizontal, -5)  // The editor keeps 5 points free at each side.
      NoteLinks(text: text)
    }
  }
}
extension View {
  /// Shift-Return goes on in the next line of the task.
  func nextLine(_ next: @escaping () -> Void) -> some View {
    onKeyPress(keys: [.return], phases: .down) { press in
      guard press.modifiers.contains(.shift) else { return .ignored }
      next()
      return .handled
    }
  }
}
/// Text with web and mail addresses to click.
struct LinkedText: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    // Links would be in the color of the system otherwise.
    Text(attributed).tint(.primary)
  }
  private var attributed: AttributedString {
    var result = AttributedString(text)
    for (range, url) in WorkItem.linkRanges(in: text) {
      guard let range = Range(range, in: result) else { continue }
      result[range].link = url
      result[range].underlineStyle = .single
    }
    return result
  }
}
/// The addresses in a text that is being edited, where they cannot be clicked.
struct NoteLinks: View {
  let text: String
  var body: some View {
    let links = WorkItem.links(in: text).prefix(5)
    if !links.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(links, id: \.self) { url in
          Link(destination: url) {
            Label(label(url), systemImage: url.scheme == "mailto" ? "envelope" : "link")
              .lineLimit(1).truncationMode(.middle)
          }.help(url.absoluteString)
        }
      }.font(.system(size: 12))
    }
  }
  private func label(_ url: URL) -> String {
    let text = url.absoluteString
    for start in ["https://", "http://", "mailto:"] where text.lowercased().hasPrefix(start) {
      return String(text.dropFirst(start.count))
    }
    return text
  }
}

/// The notes of the task in focus, to read while working on it and to write down more.
struct FocusNotes: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  /// Nil while the notes are only shown.
  @State private var draft: String?
  /// The notes as they were when writing began.
  @State private var original = ""
  @FocusState private var line: TaskLine?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if draft != nil {
        NotesField(
          text: Binding(get: { draft ?? "" }, set: { if draft != nil { draft = $0 } }),
          line: $line
        ).onAppear { line = .notes }
        HStack {
          Spacer()
          Button("Done", action: save).buttonStyle(.plain).foregroundStyle(KP.focus)
            .help("Save the notes")
        }
      } else if task.notes.isEmpty {
        Button(action: edit) {
          HStack(spacing: 10) {
            Image(systemName: "note.text")
            Text("Add notes")
            Spacer(minLength: 0)
          }.foregroundStyle(KP.secondary)
            // The whole box can be clicked, not only what is inside its padding.
            .padding(.horizontal, 11).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, -11).padding(.vertical, -9)
      } else {
        HStack(alignment: .top, spacing: 8) {
          LinkedText(task.notes).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          Button(action: edit) { Image(systemName: "pencil").contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(KP.secondary).help("Edit notes")
            .accessibilityLabel("Edit notes")
        }
      }
    }.font(.system(size: 13)).padding(.horizontal, 11).padding(.vertical, 9)
      .overlay {
        RoundedRectangle(cornerRadius: 10).strokeBorder(draft == nil ? KP.control : KP.focus)
      }
      .finishesEditing(isDetail: true, save)
  }
  private func edit() {
    original = task.notes
    draft = task.notes
  }
  private func save() {
    guard let draft else { return }
    self.draft = nil
    store.setNotes(task.id, from: original, to: draft)
  }
}

/// Menu entries for what can be changed about a task without opening it.
struct DetailButtons: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var before: () -> Void = {}
  var copied: (WorkItem) -> Void = { _ in }
  var body: some View {
    Button(task.important ? "Not important" : "Mark as important") {
      before()
      store.setImportant(task, !task.important)
    }
    let tags = store.tags
    if !tags.isEmpty {
      Menu("Tags") {
        ForEach(tags) { tag in
          Toggle(
            tag.name,
            isOn: Binding(
              get: { task.tags.contains { Tag.key($0) == tag.id } },
              set: { on in
                before()
                store.setTag(tag.name, on: task, on)
              }))
        }
      }
    }
    Button("Duplicate") {
      before()
      if let copy = store.duplicate(task) { copied(copy) }
    }
  }
}

extension Store {
  func setImportant(_ item: WorkItem, _ important: Bool) {
    undoable(important ? "Mark as Important" : "Mark as Not Important") {
      update(item.id) { $0.important = important }
    }
  }
  func setTag(_ name: String, on item: WorkItem, _ on: Bool) {
    undoable(on ? "Add Tag" : "Remove Tag") {
      update(item.id) { task in
        let rest = task.tags.filter { Tag.key($0) != Tag.key(name) }
        task.tags = on ? known(rest + [name]) : rest
      }
    }
  }
  /// Notes that changed elsewhere since writing began are kept as well.
  func setNotes(_ id: UUID, from old: String, to text: String) {
    guard text != old, let task = task(id) else { return }
    var (before, after) = (task, task)
    before.notes = old
    after.notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard before != after else { return }
    undoable("Edit Notes") { update(id) { $0.apply(from: before, to: after) } }
  }
}
