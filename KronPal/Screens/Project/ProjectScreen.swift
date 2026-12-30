import SwiftUI

struct ProjectScreen: View {
  let projectID: UUID
  @Environment(Store.self) private var store
  var body: some View {
    if let project = store.project(projectID) {
      if project.archived == nil {
        ProjectDetail(project: project.withoutArchive).id(projectID)
      } else {
        ArchivedProject(project: project).id(projectID)
      }
    }
  }
}

struct ProjectDetail: View, RowEditing {
  let project: Project
  @Environment(Store.self) var store
  @State var editor: ProjectDraft?
  @State var taskEditor = TaskEditor()
  @State var inline: InlineEdit?
  @State var selected: UUID?
  @State var folded = Set<UUID>()
  /// Groups and parent tasks whose done tasks are shown.
  @State var doneShown = Set<UUID>()
  @State var archiveShown = false
  @State var dragging: OutlineItem?
  @State var dragCount = 0
  /// Where the pointer was sideways when the drag began.
  @State var dragStart: CGFloat?
  @State var dropMark: DropMark?
  /// Height of the drop line inside the outline.
  @State var dropLineY: CGFloat = 0
  /// Where the rows are open. Follows the drop line with a short delay.
  @State var openGap: CGFloat?
  @State var autoscroll = OutlineScroll()
  /// A task just ticked off. It keeps its place until the pointer leaves, so it is easy to undo.
  @State var lingering: (id: UUID, subtitle: String?)?
  @State var scrollTarget: UUID?
  @State var searching = false
  @State var query = ""
  @FocusState var searchFocus: Bool
  @State var hovering: UUID?
  @State private var initialized = false
  var tasks: [WorkItem] { store.tasks(in: project) }
  var body: some View {
    GeometryReader { geo in
      let margin: CGFloat = geo.size.width < 1000 ? 18 : 32
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          header.padding(.bottom, 24)
          progress.padding(.bottom, 30)
          outline(margin: margin)
        }.padding(.horizontal, margin).padding(.top, 20)
        ProjectPanel(project: project) { editor = ProjectDraft(.note, store: store) }
          .frame(width: min(320, max(260, geo.size.width * 0.30)))
      }
    }
    .onAppear {
      guard !initialized else { return }
      initialized = true
      for group in project.groups.dropFirst(2)
      where !tasks.contains(where: {
        $0.groupID == group.id && ($0.done || $0.id == store.current?.id)
      }) { folded.insert(group.id) }
      for task in tasks where task.id != store.current?.id && !task.done {
        let children = store.children(task.id)
        if !children.isEmpty && children.allSatisfy(\.done) { folded.insert(task.id) }
      }
      if let task = store.task(store.located), task.projectID == project.id { reveal(task) }
      store.located = nil
    }
    .environment(taskEditor).finishesEditing { endEditing() }.finishes(taskEditor, in: store)
    .finishesEditing(isDetail: true, endDetails)
    .deletesTask { if let task = deletable { removeWithKey(task) } }
    .sheet(item: $editor) { draft in
      ProjectEditor(project: project, draft: draft) { id in
        folded.remove(id)
        query = ""
      }
    }
    #if os(macOS)
      .background(
        RowKeys(edit: { inline }) { event in
          guard editor == nil, taskEditor.draft == nil, !searchFocus else { return false }
          let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
          if [125, 126].contains(event.keyCode), flags == .option, let task = store.task(selected),
            visibleRows.contains(task.id)
          {
            if !isFiled(task) { store.shift(task, event.keyCode == 125 ? 1 : -1) }
            return true
          }
          return press(event)
        })
    #endif
  }

  /// The task being typed or selected, unless a popover or the search field is in use.
  private var deletable: WorkItem? {
    guard editor == nil, taskEditor.draft == nil, !searchFocus, inline?.draft == nil,
      let task = store.task(inline?.id ?? selected), visibleRows.contains(task.id)
    else { return nil }
    return task
  }
  /// Opens everything a task is hidden in and selects it.
  private func reveal(_ task: WorkItem) {
    var seen: Set<UUID> = []
    var next: WorkItem? = task
    while let item = next, seen.insert(item.id).inserted {
      let parent = store.task(item.parentID)
      if let owner = parent?.id ?? item.groupID {
        folded.remove(owner)
        if store.settled(item) { doneShown.insert(owner) }
      }
      next = parent
    }
    selected = task.id
    scrollTarget = task.id
  }
  func edit(_ kind: ProjectDraft.Kind) { editor = ProjectDraft(kind, store: store) }
  /// Everything about a task in one card.
  func details(_ task: WorkItem) {
    endEditing()
    selected = task.id
    searchFocus = false
    taskEditor.open(TaskDraft(task, store: store), at: .row(task.id), in: store)
  }
  func restore() {
    endEditing()
    store.undo()
    folded.removeAll()
    query = ""
  }
  var deadline: String {
    guard let date = project.deadline else { return "No deadline" }
    let days =
      store.calendar.dateComponents([.day], from: store.today, to: store.day(0, from: date)).day
      ?? 0
    let label = project.isExam ? "Exam on " : "Due "
    let count = "\(abs(days)) day" + (abs(days) == 1 ? "" : "s")
    return label + date.formatted(.dateTime.locale(Locale(identifier: "en_GB")).day().month(.wide))
      + (days == 0 ? ", today" : days < 0 ? ", \(count) ago" : ", in \(count)")
  }
  var header: some View {
    VStack(spacing: 12) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
          Text(project.name).font(.system(size: 29, weight: .light)).lineLimit(1).help(project.name)
          Text(deadline).font(.system(size: 14)).foregroundStyle(KP.secondary).lineLimit(1).help(
            deadline)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          .onTapGesture(count: 2) { edit(.project(project)) }
        Button {
          searching.toggle()
          query = ""
          searchFocus = searching
        } label: {
          control("magnifyingglass")
        }.buttonStyle(.plain).help("Search project").keyboardShortcut("f")
        Menu {
          Button("Edit project…") { edit(.project(project)) }
          Button("New group…") { edit(.group(nil)) }
          Button("New note…") { edit(.note) }
          Button("Expand all") {
            folded.removeAll()
            doneShown = Set(project.groups.map(\.id) + tasks.map(\.id))
          }
          Button("Collapse all") {
            folded = Set(project.groups.map(\.id) + tasks.map(\.id))
            doneShown.removeAll()
          }
          Button("Archive project") { store.archive(project.id) }
          Button(store.undoTitle) { restore() }.disabled(!store.canUndo)
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(
          width: 40, height: 32
        ).background(KP.raised, in: Capsule()).help("Project options")
        PillButton(title: "New task", icon: "plus", fill: KP.focus, ink: .black) {
          addTask()
        }.fixedSize().keyboardShortcut("n")
      }
      if searching {
        TextField("Search titles, notes, #tags and groups", text: $query).focused($searchFocus)
          .onAppear { searchFocus = true }
          .onSubmit { searchFocus = false }
      }
    }
  }
  func control(_ icon: String) -> some View {
    Image(systemName: icon).font(.system(size: 14, weight: .semibold)).frame(width: 40, height: 32)
      .background(KP.raised, in: Capsule())
  }
  var progress: some View {
    let summary = store.progress(project, without: store.draftID)
    let minutes = Int(summary.invested / 60)
    let segments = min(40, summary.total)
    return HStack(spacing: 32) {
      VStack(spacing: 7) {
        HStack {
          Text("Tasks done")
          Spacer()
          Text("\(summary.done) of \(summary.total)").foregroundStyle(KP.secondary)
            .contentTransition(.numericText(value: Double(summary.done)))
            .animation(KP.motion(.snappy), value: summary.done)
        }
        SegmentedBar(
          count: segments, value: Double(segments * summary.done) / Double(max(1, summary.total)),
          color: project.color.ink)
      }
      VStack(spacing: 7) {
        HStack {
          Text("Time invested")
          Spacer(minLength: 4)
          Text(
            KP.duration(minutes) + " of about "
              + KP.duration(
                summary.estimate >= 300 ? ((summary.estimate + 30) / 60) * 60 : summary.estimate)
          ).foregroundStyle(KP.secondary)
        }
        SegmentedBar(count: 1, value: Double(minutes) / Double(max(1, summary.estimate)))
      }
    }.font(.system(size: 14)).lineLimit(1).minimumScaleFactor(0.75)
  }
}

extension Project {
  var isExam: Bool { name.lowercased().split(separator: " ").last == "exam" }
}
