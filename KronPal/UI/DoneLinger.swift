import SwiftUI

/// Keeps tasks that were just ticked off in their list for a moment, so the tick can be seen and
/// taken back. They leave together, so rows never move while several are ticked off in a row.
@Observable final class DoneLinger {
  struct Held {
    let id: UUID
    let list: String
    let index: Int
    let detail: String?
    /// When it was last touched before it was ticked off.
    let touched: Date
    /// A habit loses its time when it is ticked off. Until it leaves, it is shown with it.
    let start: Date?
    let duration: Int?
  }
  private(set) var held: [Held] = []
  @ObservationIgnored private var timer: Task<Void, Never>?

  /// Call right before the task is toggled, with the rows it is shown among.
  func willToggle<Rows: RandomAccessCollection>(
    _ task: WorkItem, in list: String = "", among rows: Rows, detail: String? = nil
  ) where Rows.Element: Identifiable, Rows.Element.ID == UUID, Rows.Index == Int {
    let index = rows.firstIndex { $0.id == task.id } ?? 0
    willToggle(task, in: list, at: index, detail: detail)
  }
  /// The index is its place among the shown rows.
  func willToggle(
    _ task: WorkItem, in list: String = "", at index: Int, detail: String? = nil,
    delay: Duration = .seconds(1.2)
  ) {
    held.removeAll { $0.id == task.id }
    if !task.done {
      held.append(
        Held(id: task.id, list: list, index: index, detail: detail, touched: task.touched,
          start: task.start, duration: task.duration))
    }
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      withAnimation(KP.motion(.smooth(duration: 0.35))) { self?.held = [] }
    }
  }
  func detail(_ id: UUID) -> String? { held.first { $0.id == id }?.detail }

  /// The open rows with the held ones back in their places.
  func rows<Row: Identifiable>(
    _ open: [Row], in list: String = "", store: Store, make: (WorkItem) -> Row
  ) -> [Row] where Row.ID == UUID {
    var result = open
    for item in held.filter({ $0.list == list }).sorted(by: { $0.index < $1.index }) {
      guard var task = store.task(item.id), store.ticked(task),
        !result.contains(where: { $0.id == task.id })
      else { continue }
      if task.start == nil { (task.start, task.duration) = (item.start, item.duration) }
      result.insert(make(task), at: min(item.index, result.count))
    }
    return result
  }
}
