import SwiftUI
import UniformTypeIdentifiers

/// What is being dragged to the calendar. Only one drag exists at a time.
enum PlanDrag: Equatable {
  case task(UUID), project(UUID), group(UUID)
  static var item: PlanDrag?
}

extension Store {
  /// How long something is on the calendar when it is dropped there. Nil if it cannot be planned.
  func planLength(_ item: PlanDrag) -> Int? {
    switch item {
    case .task(let id): task(id).flatMap { $0.done || data.archive.contains($0) ? nil : $0.minutes }
    case .project(let id): project(id).flatMap { $0.archived == nil ? TimeBlock.defaultLength : nil }
    case .group(let id):
      owner(of: id).flatMap {
        data.archive.contains($0.id, id) ? nil : TimeBlock.defaultLength
      }
    }
  }
  /// Title and color while it is dragged.
  func look(_ item: PlanDrag) -> (String, Tone)? {
    switch item {
    case .task(let id): return task(id).map { ($0.title, color($0)) }
    case .project(let id): return project(id).map { ($0.name, $0.color.tone) }
    case .group(let id):
      return owner(of: id).map { owner in
        let block = TimeBlock(projectID: owner.id, groupID: id, start: today)
        return (data.name(of: block), owner.color.tone)
      }
    }
  }
  /// Puts it on the calendar and returns the ID of what is there now.
  @discardableResult func plan(_ item: PlanDrag, at start: Date) -> UUID? {
    guard planLength(item) != nil else { return nil }
    switch item {
    case .task(let id):
      undoable("Schedule") { update(id) { $0.start = start } }
      return id
    case .project(let id): return reserve(id, start: start).id
    case .group(let id): return owner(of: id).map { reserve($0.id, group: id, start: start).id }
    }
  }
  private func owner(of group: UUID) -> Project? {
    data.projects.first { $0.groups.contains { $0.id == group } }
  }
  /// Sets time aside and shows it on the calendar.
  func reserveAndShow(_ project: UUID, group: UUID? = nil) {
    revealed = reserve(project, group: group).id
    screen = .overview
  }
}

/// What the pointer carries. It floats above it, so that the time below stays visible.
private struct PlanDragChip: View {
  let store: Store
  let item: PlanDrag
  /// Where the pointer is, seen from the middle of the row.
  let point: CGPoint
  private static let height: CGFloat = 26
  private static let gap: CGFloat = 12
  var body: some View {
    if let (title, hue) = store.look(item) {
      let y = point.y - Self.gap - Self.height / 2
      Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(hue.ink)
        .padding(.horizontal, 10).frame(height: Self.height)
        .background(hue.tint, in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: 220)
        // The system puts the middle of this picture over the middle of the row.
        .padding(point.x > 0 ? .leading : .trailing, 2 * abs(point.x))
        .padding(y > 0 ? .top : .bottom, 2 * abs(y)).fixedSize()
    }
  }
}

private struct PlanDraggable: ViewModifier {
  @Environment(Store.self) private var store
  let item: PlanDrag
  let provider: () -> NSItemProvider
  @State private var size = CGSize.zero
  @State private var pointer: CGPoint?
  @State private var drags = 0
  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: {
        size = $0
      }
      // The picture is drawn before the drag begins, so it has to follow the pointer until then.
      .onContinuousHover { phase in
        guard case .active(let point) = phase else { return }
        // A few points more or less make no difference.
        let near = CGPoint(x: (point.x / 4).rounded() * 4, y: (point.y / 4).rounded() * 4)
        if pointer != near { pointer = near }
      }
      .onDrag {
        // SwiftUI asks only once what is dragged, until something changes.
        Task { @MainActor in drags += 1 }
        return provider()
      } preview: { [drags] in
        PlanDragChip(
          store: store, item: item,
          point: pointer.map { CGPoint(x: $0.x - size.width / 2, y: $0.y - size.height / 2) }
            ?? .zero
        ).id(drags)
      }
  }
}

extension View {
  /// Can be picked up and dropped on the calendar.
  func planDrag(_ item: PlanDrag, provider: (() -> NSItemProvider)? = nil) -> some View {
    modifier(PlanDraggable(item: item, provider: provider ?? { .planItem(item) }))
  }
}

/// Lets tasks, groups and projects be dropped on the visible days.
struct PlanDrop: DropDelegate {
  let store: Store
  let drag: BlockDrag
  /// The time at a point, nil outside of the days.
  let time: (CGPoint) -> Date?
  let finish: (UUID) -> Void

  static let types: [UTType] = [.planItem, .outlineItem]

  /// Tasks begin where the pointer is, on quarter hours.
  static func minute(at y: CGFloat, hour: CGFloat) -> Int {
    min(1425, max(0, Int(y / hour * 4) * 15))
  }

  func validateDrop(info: DropInfo) -> Bool { PlanDrag.item.flatMap(store.planLength) != nil }
  func dropEntered(info: DropInfo) { hover(info.location) }
  func dropUpdated(info: DropInfo) -> DropProposal? {
    hover(info.location)
    return DropProposal(operation: drag.preview == nil ? .forbidden : .move)
  }
  func dropExited(info: DropInfo) { clear() }
  func performDrop(info: DropInfo) -> Bool { drop(at: info.location) }

  func drop(at point: CGPoint) -> Bool {
    defer {
      clear()
      PlanDrag.item = nil
    }
    guard let item = PlanDrag.item, let start = time(point),
      let id = store.plan(item, at: start)
    else { return false }
    finish(id)
    return true
  }
  /// Shows where it would land.
  func hover(_ point: CGPoint) {
    guard let item = PlanDrag.item, let start = time(point),
      let length = store.planLength(item)
    else { return clear() }
    let id = if case .task(let id) = item { id } else { BlockDrag.newBlock }
    let next = BlockDrag.Preview(task: id, start: start, length: length)
    guard drag.preview != next else { return }
    if drag.preview != nil { Feedback.snap() }
    drag.planned = item
    drag.preview = next
  }
  private func clear() {
    if drag.preview != nil { drag.preview = nil }
    if drag.planned != nil { drag.planned = nil }
  }
}

/// Opens the calendar when something is held over its entry in the sidebar.
struct OpensCalendar: ViewModifier {
  @Environment(Store.self) private var store
  @State private var targeted = false
  func body(content: Content) -> some View {
    content
      .overlay {
        RoundedRectangle(cornerRadius: 8).strokeBorder(KP.focus, lineWidth: 2)
          .opacity(targeted ? 1 : 0).allowsHitTesting(false)
      }
      .onDrop(of: PlanDrop.types, isTargeted: $targeted) { _ in false }
      .task(id: targeted) {
        guard targeted, store.screen != .overview else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        store.screen = .overview
      }
  }
}

/// Time set aside for a project: what for, when, and what is left to do in it.
struct TimeBlockPopover: View {
  @Environment(Store.self) private var store
  @Environment(TaskEditor.self) private var editor
  let id: UUID

  var body: some View {
    if let block = store.block(id), let project = store.project(block.projectID)?.withoutArchive {
      let hue = store.color(block)
      let tasks = store.openTasks(in: block)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          Capsule().fill(hue.ink).frame(width: 4)
          VStack(alignment: .leading, spacing: 2) {
            Text(project.name).font(.system(size: 17, weight: .semibold)).lineLimit(2)
            if project.groups.count > 1 {
              Menu(project.groups.first { $0.id == block.groupID }?.name ?? "All groups") {
                Button("All groups") { store.updateBlock(id) { $0.groupID = nil } }
                Divider()
                ForEach(project.groups) { group in
                  Button(group.name) { store.updateBlock(id) { $0.groupID = group.id } }
                }
              }.fixedSize().help("What this time is for")
            }
          }.padding(.vertical, 10)
          Spacer(minLength: 0)
        }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
        VStack(alignment: .leading, spacing: 8) { ScheduleFields(draft: time(block)) }
          .padding(.vertical, 10).modifier(PopoverCard())
        VStack(alignment: .leading, spacing: 6) {
          if tasks.isEmpty { Text("No open tasks left here").foregroundStyle(.secondary) }
          ForEach(tasks.prefix(4)) { task in
            HStack {
              Text(task.title).lineLimit(1)
              Spacer()
              Text(KP.duration(task.minutes)).foregroundStyle(.secondary)
            }.help(task.title)
          }
          if tasks.count > 4 { Text("+\(tasks.count - 4) more").foregroundStyle(.secondary) }
        }.padding(.vertical, 10).modifier(PopoverCard())
        HStack {
          Button("Delete", role: .destructive) { remove() }
          Spacer()
          Button("Start focus") {
            editor.close(in: store)
            store.focus(on: block)
          }.buttonStyle(FocusButtonStyle()).help("Choose what to work on")
        }
      }.font(.system(size: 13)).padding(14).frame(width: 320)
    }
  }

  private func remove() {
    editor.close(in: store)
    editor.deselect()
    store.deleteBlock(id)
  }
  /// The same fields as for a task. Taking the time away removes the block.
  private func time(_ block: TimeBlock) -> Binding<TaskDraft> {
    Binding {
      var draft = TaskDraft(start: block.start)
      draft.scheduled = true
      draft.length = block.duration
      return draft
    } set: { draft in
      guard draft.scheduled else { return remove() }
      store.updateBlock(id) {
        $0.start = draft.start
        $0.duration = draft.length
      }
    }
  }
}
