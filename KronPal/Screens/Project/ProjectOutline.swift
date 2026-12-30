import SwiftUI

extension ProjectDetail {
  /// Rows in the order they are shown, for keyboard selection.
  var visibleRows: [UUID] {
    func walk(_ items: [WorkItem], in owner: UUID, _ all: Bool) -> [UUID] {
      let (done, rest) = split(items)
      return (shown(done, of: owner) + rest).flatMap { task -> [UUID] in
        let show = all || store.finds(SearchWords(query), in: task)
        guard show || matches(task) else { return [] }
        let open = !folded.contains(task.id) || !query.isEmpty
        return [task.id] + (open ? walk(store.children(task.id), in: task.id, show) : [])
      }
    }
    return project.groups.flatMap { group -> [UUID] in
      guard !folded.contains(group.id) || !query.isEmpty else { return [] }
      return walk(
        store.roots(in: group.id), in: group.id,
        query.isEmpty || group.name.localizedCaseInsensitiveContains(query))
    }
  }
  func nest(_ task: WorkItem, out: Bool) {
    if out {
      store.outdent(task)
    } else if isFiled(task) {
      // Done tasks are sorted, so the task above is the one on screen.
      let rows = store.sortedDone(split(store.siblings(task)).done)
      guard let i = rows.firstIndex(where: { $0.id == task.id }), i > 0 else { return }
      store.undoable("Indent") {
        _ = store.place(task.id, at: DropMark(item: .task(rows[i - 1].id), edge: nil))
      }
    } else {
      store.indent(task)
    }
    if let parent = store.task(task.id)?.parentID { folded.remove(parent) }
    showDone(around: task.id)
  }
  /// Opens the done line a task that was just moved would hide behind. A search has no such lines.
  func showDone(around id: UUID) {
    guard query.isEmpty, let task = store.task(id), store.settled(task),
      let owner = task.parentID ?? task.groupID
    else { return }
    doneShown.insert(owner)
  }
  func leaveFields() { searchFocus = false }
  /// Opens an empty row to type a new task into.
  func add(at mark: DropMark) {
    endEditing()
    query = ""
    searching = false
    let id = store.beginDraft(in: project.id, at: mark)
    var next = store.task(id)
    if let group = next?.groupID { folded.remove(group) }
    while let parent = store.task(next?.parentID) {
      folded.remove(parent.id)
      next = parent
    }
    begin(id)
  }
  func add(to group: UUID) { add(at: DropMark(item: .group(group), edge: nil)) }
  /// The line right below a task. When its subtasks are shown, that is the first of them.
  func add(below task: WorkItem) {
    let first = folded.contains(task.id) ? nil : split(store.children(task.id)).rest.first
    add(
      at: first.map { DropMark(item: .task($0.id), edge: .top) }
        ?? DropMark(item: .task(task.id), edge: .bottom))
  }
  /// Below the selected task, otherwise at the end of the first group.
  func addTask() {
    endEditing()
    if let task = store.task(selected), visibleRows.contains(task.id) {
      add(below: task)
    } else if let group = project.groups.first {
      add(to: group.id)
    } else {
      edit(.group(nil))
    }
  }
  func toggle(_ id: UUID) {
    if !folded.insert(id).inserted { folded.remove(id) }
    selected = nil
  }
  /// Separates the finished tasks, which hide behind one line. A search looks through all of them.
  func split(_ items: [WorkItem]) -> (done: [WorkItem], rest: [WorkItem]) {
    guard query.isEmpty else { return ([], items) }
    let done = items.filter { task in
      store.settled(task) && lingering.map { store.contains($0.id, in: task.id) } != true
    }
    let ids = Set(done.map(\.id))
    return (done, items.filter { !ids.contains($0.id) })
  }
  /// The finished tasks in their own order. Sorting can take a while, so only if they are shown.
  func shown(_ done: [WorkItem], of owner: UUID) -> [WorkItem] {
    doneShown.contains(owner) ? store.sortedDone(done) : []
  }
  /// Whether a task is among finished ones that are sorted, so it cannot be moved by hand.
  func isFiled(_ task: WorkItem) -> Bool {
    store.data.doneOrder != .original && !split([task]).done.isEmpty
  }
  func matches(_ task: WorkItem) -> Bool {
    query.isEmpty || store.finds(SearchWords(query), in: task)
      || store.children(task.id).contains(where: matches)
  }
  /// Where the rows open up, nil unless something would land between them.
  private var gap: CGFloat? { dropMark?.edge == nil ? nil : dropLineY }
  func outline(margin: CGFloat) -> some View {
    ScrollViewReader { outline(scroller: $0, margin: margin) }
  }
  private func outline(scroller: ScrollViewProxy, margin: CGFloat) -> some View {
    MarginScroll(margin: margin) {
      VStack(spacing: 0) {
        ForEach(project.groups) { group in
          let roots = store.roots(in: group.id)
          let all = query.isEmpty || group.name.localizedCaseInsensitiveContains(query)
          if all || roots.contains(where: matches) {
            VStack(spacing: 0) {
              groupHeader(group, roots: roots).padding(
                .top, group.id == project.groups.first?.id ? 0 : 3
              ).makesRoom(at: openGap).dropTarget(self, .group(group.id), group: group.id)
              if !folded.contains(group.id) || !query.isEmpty {
                if roots.isEmpty {
                  Button("Add a task") { add(to: group.id) }.padding(8)
                    .frame(maxWidth: .infinity).makesRoom(at: openGap)
                    .dropTarget(self, .group(group.id), group: group.id)
                } else {
                  branch(roots, owner: group.id, group: group.id, depth: 0, all: all)
                }
              }
            }.overlay(alignment: dropMark?.edge == .bottom ? .bottom : .top) {
              if dropMark?.item == .group(group.id), dropMark?.edge != nil {
                DropLine(edge: dropMark?.edge, overhang: 0, position: $dropLineY)
              }
            }
          }
        }
        archivedGroups
        if project.groups.isEmpty { Button("Add a group") { edit(.group(nil)) } }
        if !query.isEmpty && !tasks.contains(where: matches)
          && !project.groups.contains(where: { $0.name.localizedCaseInsensitiveContains(query) })
          && archived.isEmpty
        {
          Text("No matching tasks or groups").foregroundStyle(KP.secondary).padding()
        }
      }.padding(.top, 6).padding(.bottom, 40).coordinateSpace(.named("outline"))
        #if os(macOS)
          .background(OutlineScrollAnchor(scroll: autoscroll))
        #endif
    }.overlay { OutlineScrollHints(scroll: autoscroll) }
      .task(id: inline?.id) {
        guard let id = inline?.id else { return }
        // The new row has to be laid out first.
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return }
        scroller.scrollTo(OutlineItem.task(id))
      }
      .task(id: scrollTarget) {
        guard let id = scrollTarget else { return }
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled else { return }
        scroller.scrollTo(OutlineItem.task(id), anchor: .center)
        scrollTarget = nil
      }
      .task(id: gap) {
        // Passing over rows quickly should not move them. After a drop they close right away.
        if dragging != nil { try? await Task.sleep(for: .milliseconds(120)) }
        guard !Task.isCancelled else { return }
        openGap = gap
      }
  }
  /// The archived groups, or those a search finds.
  private var archived: [TaskGroup] {
    (store.project(project.id)?.groups ?? []).filter {
      $0.archived != nil && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
    }
  }
  @ViewBuilder private var archivedGroups: some View {
    let groups = archived
    if !groups.isEmpty {
      let open = archiveShown || !query.isEmpty
      Button {
        archiveShown.toggle()
      } label: {
        HStack(spacing: 8) {
          Image(systemName: open ? "chevron.down" : "chevron.right")
            .font(.system(size: 11, weight: .semibold)).frame(width: 16)
          Text(groups.count == 1 ? "1 archived group" : "\(groups.count) archived groups")
            .font(.system(size: 13))
          Spacer(minLength: 0)
        }.foregroundStyle(KP.secondary).padding(.leading, 10).frame(height: 32)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).padding(.top, 12)
        // A search always shows what it finds.
        .disabled(!query.isEmpty)
        .help(open ? "Hide archived groups" : "Show archived groups")
      if open {
        ForEach(groups) { group in
          ArchivedGroup(group: group) {
            endEditing()
            store.unarchive(group.id)
          }
        }
      }
    }
  }
  func groupHeader(_ group: TaskGroup, roots: [WorkItem]) -> some View {
    let minutes = Int(
      tasks.filter { $0.groupID == group.id }.reduce(0) { $0 + store.invested($1.id) } / 60)
    let time =
      minutes > 0
      ? KP.duration(minutes) + " invested"
      : KP.duration(roots.reduce(0) { $0 + $1.estimate }) + " planned"
    let counted = roots.filter { store.habit($0) == nil && $0.id != store.draftID }
    let count =
      counted.isEmpty && !roots.isEmpty
      ? roots.count == 1 ? "1 habit, " : "\(roots.count) habits, "
      : "\(counted.count(where: \.done)) of \(counted.count) done, "
    return HStack(spacing: 8) {
      // Not a button, because a button would swallow the drag.
      HStack(spacing: 8) {
        Image(
          systemName: folded.contains(group.id) && query.isEmpty
            ? "chevron.right" : "chevron.down"
        )
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(KP.secondary).frame(width: 16)
        Text(group.name).font(.system(size: 16, weight: .regular)).help(group.name)
        let finished = !counted.isEmpty && counted.allSatisfy(\.done)
        Image(systemName: "checkmark.circle.fill").font(.system(size: 14))
          .foregroundStyle(project.color.ink).scaleEffect(finished ? 1 : 0.2)
          .opacity(finished ? 1 : 0).burst(project.color.ink, on: finished ? 1 : 0)
          .animation(KP.motion(.spring(duration: 0.35, bounce: 0.5)), value: finished)
          .accessibilityHidden(true)
        Spacer(minLength: 4)
        Text(count + time).font(
          .system(size: 13)
        ).foregroundStyle(KP.secondary)
      }.contentShape(Rectangle()).onTapGesture { toggle(group.id) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle(group.id) }
        .planDrag(.group(group.id)) { drag(.group(group.id)) }
      if hovering == group.id {
        Button {
          add(to: group.id)
        } label: {
          Image(systemName: "plus").contentShape(Rectangle())
        }.buttonStyle(.plain).help("Add task").accessibilityLabel("Add task")
        Menu {
          groupActions(group)
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Group options")
      }
    }.lineLimit(1).padding(.leading, 10).frame(height: 40)
      .background {
        if dropMark == DropMark(item: .group(group.id), edge: nil) {
          DropFrame()
        }
      }.onHover { hover(group.id, $0) }
      .contextMenu { groupActions(group) }
  }
  @ViewBuilder func groupActions(_ group: TaskGroup) -> some View {
    Button("Add task") { add(to: group.id) }
    Button("Start focus…") {
      endEditing()
      store.chooseFocus(in: FocusPlace(projectID: project.id, groupID: group.id))
    }
    Button("Reserve time") { store.reserveAndShow(project.id, group: group.id) }
    Button("Rename group…") { edit(.group(group)) }
    // New tasks need a group to go to.
    Button("Archive group") { store.archive(group.id) }.disabled(project.groups.count < 2)
    Button("Remove group…") {
      endEditing()
      edit(.remove(group))
    }
  }
  func hover(_ id: UUID, _ inside: Bool) {
    if inside { hovering = id } else if hovering == id { hovering = nil }
    if !inside, lingering?.id == id { withAnimation(.easeOut(duration: 0.2)) { lingering = nil } }
  }
  /// Keeps a task in its place when it is about to be ticked off under the pointer.
  private func linger(_ task: WorkItem) {
    lingering = task.done || hovering != task.id ? nil : (task.id, store.status(task))
  }
  /// Rows with the drop line come to the front, or the next row would cover half of it.
  func marked(in root: UUID) -> Bool {
    guard case .task(let id) = dropMark?.item else { return false }
    return store.contains(id, in: root)
  }
  func doneRow(_ owner: UUID, count: Int) -> some View {
    DoneLine(count: count, isOpen: doneShown.contains(owner)) {
      if !doneShown.insert(owner).inserted { doneShown.remove(owner) }
      selected = nil
    }
  }
  func branch(_ items: [WorkItem], owner: UUID, group: UUID, depth: Int, all: Bool) -> AnyView {
    let left = OutlineInset.left(depth)
    let (done, rest) = split(items)
    return AnyView(
      // Rows carry the gap and the indentation themselves, so a drag never falls beside them.
      VStack(spacing: 0) {
        if !done.isEmpty {
          doneRow(owner, count: done.count).makesRoom(at: openGap)
            .padding(.leading, left).dropTarget(self, nil, group: group)
        }
        ForEach(shown(done, of: owner) + rest) { task in
          let children = store.children(task.id)
          let showAll = all || store.finds(SearchWords(query), in: task)
          if showAll || matches(task) {
            VStack(spacing: 0) {
              Group {
                if inline?.id == task.id {
                  inlineRow(task)
                } else {
                  row(task, expandable: !children.isEmpty)
                }
              }.taskPopover(.row(task.id), edge: .bottom).id(OutlineItem.task(task.id))
                .makesRoom(at: openGap).padding(.vertical, 2.5).padding(.leading, left)
                .dropTarget(self, .task(task.id), group: group)
              if !children.isEmpty && (!folded.contains(task.id) || !query.isEmpty) {
                branch(children, owner: task.id, group: group, depth: depth + 1, all: showAll)
              }
            }
            // Around the subtasks too, because what lands below a task comes after all of them.
            .overlay(alignment: dropMark?.edge == .bottom ? .bottom : .top) {
              if dropMark?.item == .task(task.id), dropMark?.edge != nil {
                DropLine(edge: dropMark?.edge, position: $dropLineY).padding(.leading, left)
              }
            }.zIndex(marked(in: task.id) ? 1 : 0)
          }
        }
      }.background(alignment: .leading) {
        Rectangle().fill(KP.control).frame(width: 2)
          .padding(.leading, left - OutlineInset.step(depth) / 2 - 1)
      })
  }
  func row(_ task: WorkItem, expandable: Bool) -> some View {
    let active = selected == task.id
    let visible = hovering == task.id || active
    let spent = Int(store.invested(task.id) / 60)
    let left =
      task.id == store.current?.id ? Int(ceil(store.remaining / 60)) : task.estimate - spent
    let trailing =
      task.done
      ? KP.duration(spent > 0 ? spent : task.estimate)
      : spent > 0 || task.id == store.current?.id
        ? KP.duration(abs(left)) + (left < 0 ? " over" : " left") : KP.duration(task.minutes)
    // The old subtitle keeps the height, so the checkbox stays under the pointer.
    let detail = task.done && lingering?.id == task.id ? lingering?.subtitle : store.status(task)
    return Group {
      if active, !task.done || lingering?.id != task.id {
        SelectedTaskRow(
          task: task, trailing: task.done || spent > 0 || task.id == store.current?.id ? trailing : nil,
          willToggle: { linger(task) }, edit: { edit(task) },
          deselect: { if selected == task.id, inline == nil { selected = nil } }
        ) {
          controls(task, expandable: expandable)
        }
      } else {
        TaskRow(
          task: task, subtitle: detail, trailing: trailing,
          willToggle: { linger(task) }
        )
          // Drawn over the row so hovering never changes its width.
          .overlay(alignment: .trailing) {
            if visible {
              HStack(spacing: 10) {
                if !task.done {
                  Button {
                    store.focus(on: task)
                  } label: {
                    Image(systemName: "play.fill")
                  }.help("Start focus")
                }
                controls(task, expandable: expandable)
              }.foregroundStyle(.white).padding(.horizontal, 12).frame(maxHeight: .infinity)
                .background(
                  task.done ? KP.surface : store.color(task).tint,
                  in: RoundedRectangle(cornerRadius: 10))
            }
          }
      }
    }
      .contentShape(Rectangle()).onTapGesture { click(task) }
      .help(task.title)
      .buttonStyle(.plain).contentShape(Rectangle()).onHover { hover(task.id, $0) }
      .overlay {
        if dropMark == DropMark(item: .task(task.id), edge: nil) {
          DropFrame()
        } else if active {
          RoundedRectangle(cornerRadius: 10).stroke(project.color.ink).allowsHitTesting(false)
        }
      }
      .planDrag(.task(task.id)) { drag(.task(task.id)) }
      .contextMenu { actions(task) }
  }
  @ViewBuilder private func controls(_ task: WorkItem, expandable: Bool) -> some View {
    if expandable {
      Button {
        toggle(task.id)
      } label: {
        Image(systemName: folded.contains(task.id) ? "chevron.right" : "chevron.down")
          .contentShape(Rectangle())
      }.help("Toggle subtasks")
    }
    Menu {
      actions(task)
    } label: {
      Image(systemName: "ellipsis")
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Task options")
  }
  @ViewBuilder func actions(_ task: WorkItem) -> some View {
    Button("Edit") { edit(task) }
    Button("All details…") { details(task) }
    Button("Add subtask") { add(at: DropMark(item: .task(task.id), edge: nil)) }
    if !task.done {
      Button("Start focus") {
        endEditing()
        store.focus(on: task)
      }
    }
    if !store.children(task.id).isEmpty {
      Button(folded.contains(task.id) ? "Expand" : "Collapse") { toggle(task.id) }
    }
    DetailButtons(task: task) {
      endEditing()
    } copied: {
      selected = $0.id
    }.environment(store)
    MoveButtons(task: task) { endEditing() }.environment(store).disabled(isFiled(task))
    Button("Indent") { move(task, out: false) }
    Button("Outdent") { move(task, out: true) }.disabled(task.parentID == nil)
    Button("Delete", role: .destructive) { remove(task) }
  }
}

extension Store {
  /// A missing parent may come back, so leave the link alone.
  func roots(in group: UUID) -> [WorkItem] {
    let items = data.tasks.filter { $0.groupID == group }
    let ids = Set(items.map(\.id))
    return items.filter { $0.parentID.map(ids.contains) != true }
  }
  /// Starts or resumes a task and shows its timer.
  func focus(on task: WorkItem) {
    start(task)
    screen = .focus
  }
  /// One line about what is special right now: in focus, overdue, planned or due.
  func status(_ task: WorkItem) -> String? {
    if task.done { return nil }
    if current?.id == task.id {
      if !running { return "Focus paused" }
      return remaining < 0
        ? "In overtime" : "In focus until " + KP.time(now.addingTimeInterval(remaining))
    }
    if overdue(task) { return deadlineLabel(task) }
    return slotLabel(task) ?? deadlineLabel(task)
  }
  func slotLabel(_ task: WorkItem) -> String? {
    task.start.map {
      sessionLabel($0) + "–" + KP.time($0.addingTimeInterval(Double(task.minutes) * 60))
    }
  }
  func deadlineLabel(_ task: WorkItem) -> String? {
    if let habit = habit(task) { return dueLabel(habit) }
    guard let date = task.deadline else { return nil }
    guard overdue(task) else {
      return "Due " + date.formatted(.dateTime.month().day())
        + (dueTime(task).map { ", " + $0 } ?? "")
    }
    // A weekday alone is only clear within the last week.
    return "Overdue since "
      + (date >= day(-6)
        ? date.formatted(.dateTime.weekday(.wide))
        : date.formatted(.dateTime.month().day().year()))
  }
  /// The time of day of a deadline that has one, such as one from Apple Reminders.
  func dueTime(_ task: WorkItem) -> String? {
    task.deadline.flatMap { $0 == day(0, from: $0) ? nil : KP.time($0) }
  }
  func sessionLabel(_ date: Date) -> String { dayName(date) + ", " + KP.time(date) }
  func dayName(_ date: Date) -> String {
    let d = day(0, from: date)
    return d == today
      ? "Today"
      : d == day(1)
        ? "Tomorrow"
        : d > today && d < day(7)
          ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month().day())
  }
}
