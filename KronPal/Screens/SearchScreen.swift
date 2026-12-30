import SwiftUI

/// Finds tasks in all projects and the inbox, by text and by tag.
struct SearchScreen: View {
  @Environment(Store.self) private var store
  @State private var editor = TaskEditor()
  @State private var linger = DoneLinger()
  /// Nil until the user decides. Then done tasks only show if there is nothing else.
  @State private var doneShown: Bool?
  @State private var renaming: String?
  @State private var newName = ""
  @FocusState private var typing: Bool

  var body: some View {
    @Bindable var store = store
    let order = store.data.searchOrder
    let found = store.found(store.search, by: order)
    let held = Dictionary(
      linger.held.map { ($0.id, $0.touched) }, uniquingKeysWith: { first, _ in first })
    let open = found.filter { !$0.done || held[$0.id] != nil }
    let done = found.filter { $0.done && held[$0.id] == nil }.lastFinishedFirst()
    let showsDone = doneShown ?? open.isEmpty
    let tags = store.tags
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top) {
        Text("Search").font(.system(size: 29, weight: .light))
        Spacer()
        if !store.search.isEmpty {
          OrderMenu(
            order: $store.data.searchOrder, choices: TaskOrder.allCases.filter { $0 != .list })
        }
      }
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").foregroundStyle(KP.secondary)
        TextField(
          "Search", text: $store.search.text,
          prompt: Text("Titles, notes, tags and projects").foregroundStyle(KP.secondary)
        ).textFieldStyle(.plain).focused($typing)
          #if os(macOS)
            .onExitCommand { store.search = TaskSearch() }
          #endif
        if !store.search.isEmpty {
          Button {
            store.search = TaskSearch()
            typing = true
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(KP.secondary)
          }.buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
        }
      }.font(.system(size: 15)).padding(.horizontal, 13).frame(height: 40)
        .overlay {
          RoundedRectangle(cornerRadius: 10).strokeBorder(typing ? KP.focus : KP.control)
        }
      MarginScroll(margin: 32) {
        LazyVStack(alignment: .leading, spacing: 5) {
          if tags.isEmpty {
            if store.search.isEmpty {
              Text("Tags you add to tasks show up here.").foregroundStyle(KP.secondary)
            }
          } else {
            FlowLayout(spacing: 8) { ForEach(tags) { chip($0) } }.padding(.bottom, 14)
          }
          if !store.search.isEmpty {
            Text(open.count == 1 ? "1 open task" : "\(open.count) open tasks")
              .font(.system(size: 14)).foregroundStyle(KP.secondary).padding(.bottom, 4)
            ForEach(ListLine.lines(store.sections(open, by: order, held: held))) { line in
              switch line {
              case .title(let title, let count, _): SectionTitle(title: title, count: count)
              case .task(let task): row(task, at: 0)
              }
            }
            if !done.isEmpty {
              doneToggle(done.count, isOn: showsDone)
              if showsDone { ForEach(done) { row($0, at: 0) } }
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 40)
      }
    }.padding(.horizontal, 32).padding(.top, 20)
      .environment(editor).finishes(editor, in: store)
      .onAppear { typing = true }
      .onChange(of: tags, initial: true) {
        // Undone, renamed, removed or archived, maybe on another screen: nothing says any longer what is being shown.
        if let tag = store.search.tag, !tags.contains(where: { $0.id == Tag.key(tag) }) {
          store.search.tag = nil
        }
      }
      .alert(
        "Rename “\(renaming ?? "")”",
        isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
        presenting: renaming
      ) { tag in
        TextField("Name", text: $newName)
        Button("Rename") { rename(tag) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("This changes it on all tasks, also archived ones. The name of another tag makes the two one.")
      }
  }

  private func chip(_ tag: TagCount) -> some View {
    let isOn = store.search.tag.map(Tag.key) == tag.id
    return Button {
      store.search.tag = isOn ? nil : tag.name
    } label: {
      TagChip(name: tag.name, count: tag.open, isOn: isOn)
    }.buttonStyle(.plain)
      .accessibilityLabel("Tag \(tag.name), \(tag.open) open")
      .accessibilityAddTraits(isOn ? .isSelected : [])
      .contextMenu {
        Button("Rename…") {
          newName = tag.name
          renaming = tag.name
        }
        Button("Remove from all tasks", role: .destructive) { store.renameTag(tag.name, to: nil) }
      }
  }
  private func rename(_ tag: String) {
    guard let name = Tag.split(newName).first, Tag.split(newName).count == 1 else { return }
    let isShown = store.search.tag.map(Tag.key) == Tag.key(tag)
    store.renameTag(tag, to: name)
    if isShown { store.search.tag = name }
  }
  private func doneToggle(_ count: Int, isOn: Bool) -> some View {
    Button {
      doneShown = !isOn
    } label: {
      HStack(spacing: 8) {
        Image(systemName: isOn ? "chevron.down" : "chevron.right")
          .font(.system(size: 11, weight: .semibold)).frame(width: 16)
        Text("\(count) done").font(.system(size: 13))
        Spacer(minLength: 0)
      }.foregroundStyle(KP.secondary).padding(.horizontal, 11).frame(height: 28)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).help(isOn ? "Hide done tasks" : "Show done tasks")
  }

  private func row(_ task: WorkItem, at index: Int) -> some View {
    TaskRow(
      task: task, subtitle: linger.detail(task.id) ?? detail(task),
      willToggle: { linger.willToggle(task, at: index, detail: detail(task)) }
    ).contentShape(Rectangle()).onTapGesture { edit(task) }.help(task.title)
      .planDrag(.task(task.id))
      .contextMenu {
        Button("Edit task…") { edit(task) }
        if task.projectID != nil { Button("Show in project") { store.locate(task) } }
        if !task.done { Button("Start focus") { store.focus(on: task) } }
        DetailButtons(task: task).environment(store)
        Button("Delete", role: .destructive) { store.delete(task) }
      }.taskPopover(.row(task.id), edge: .bottom)
  }
  private func detail(_ task: WorkItem) -> String? {
    let order = store.data.searchOrder
    // The title of the section already says which project it is.
    let place = order == .project ? store.task(task.parentID)?.title : store.place(task)
    let parts = [place, store.detail(task, by: order)].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  private func edit(_ task: WorkItem) {
    // A task just ticked off is about to leave and would take the popover with it.
    guard !task.done || !linger.held.contains(where: { $0.id == task.id }) else { return }
    editor.open(TaskDraft(task, store: store), at: .row(task.id), in: store)
  }
}

extension Store {
  /// Shows a task where it is in its project.
  func locate(_ task: WorkItem) {
    guard let project = task.projectID, self.project(project) != nil else { return }
    located = task.id
    screen = .project(project)
  }
}

#if os(macOS)
  struct SearchCommands: Commands {
    let store: Store
    var body: some Commands {
      CommandGroup(after: .textEditing) {
        Button("Search Everything") { store.screen = .search }.keyboardShortcut("k")
      }
    }
  }
#endif
