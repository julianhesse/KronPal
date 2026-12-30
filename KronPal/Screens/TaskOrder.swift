import SwiftUI

/// How the inbox and the results of a search are sorted. Most orders also split them into sections.
nonisolated enum TaskOrder: String, Codable, CaseIterable {
  case match, project, newest, important, scheduled, deadline, untouched, shortest, list

  var name: String {
    switch self {
    case .match: "Best match"
    case .project: "Project"
    case .newest: "Newest"
    case .important: "Important first"
    case .scheduled: "Scheduled"
    case .deadline: "Deadline"
    case .untouched: "Longest untouched"
    case .shortest: "Shortest"
    case .list: "Reminders list"
    }
  }
  var icon: String {
    switch self {
    case .match: "magnifyingglass"
    case .project: "folder"
    case .newest: "clock"
    case .important: "star"
    case .scheduled: "calendar"
    case .deadline: "flag"
    case .untouched: "hourglass"
    case .shortest: "bolt"
    case .list: "list.bullet"
    }
  }
}

/// How the done tasks are sorted, the same in all lists.
nonisolated enum DoneOrder: String, Codable, CaseIterable {
  /// The original order is the one made by hand in projects.
  case latest, earliest, name, time, original

  var name: String {
    switch self {
    case .latest: "Last finished first"
    case .earliest: "First finished first"
    case .name: "Name"
    case .time: "Most time spent"
    case .original: "Original order"
    }
  }
  var icon: String {
    switch self {
    case .latest: "arrow.down"
    case .earliest: "arrow.up"
    case .name: "textformat"
    case .time: "clock"
    case .original: "list.bullet"
    }
  }
}

extension Store {
  /// Sorts done tasks as chosen. Equal ones keep their order, and those nobody knows the finish
  /// time of come last either way.
  func sortedDone(_ tasks: [WorkItem]) -> [WorkItem] {
    func sorted<Key>(by key: (WorkItem) -> Key, _ before: (Key, Key) -> Bool) -> [WorkItem] {
      tasks.enumerated().map { (index: $0, task: $1, key: key($1)) }.sorted {
        if before($0.key, $1.key) { return true }
        return !before($1.key, $0.key) && $0.index < $1.index
      }.map(\.task)
    }
    switch data.doneOrder {
    case .latest: return sorted(by: { $0.completed ?? .distantPast }, >)
    case .earliest: return sorted(by: { $0.completed ?? .distantFuture }, <)
    case .name:
      return sorted(by: \.title) { $0.localizedStandardCompare($1) == .orderedAscending }
    case .time: return sorted(by: { invested($0.id) }, >)
    case .original: return tasks
    }
  }
}

struct TaskSection: Identifiable, Equatable {
  let title: String
  var tasks: [WorkItem]
  var id: String { title }
}

extension Store {
  /// Sorts open top-level tasks. A task counts with its open subtasks, so one with a step planned
  /// for today is under Today. `held` has the tasks ticked off a moment ago with the time they were
  /// last touched before that, which keeps them in place.
  func inboxSections(
    _ tasks: [WorkItem], in inbox: Inbox, by order: TaskOrder, held: [UUID: Date] = [:]
  ) -> [TaskSection] {
    sections(tasks, by: order, held: held) { inbox.rows(of: $0).map(\.item) }
  }
  /// `family` has a task and those below it that are shown with it.
  func sections(
    _ tasks: [WorkItem], by order: TaskOrder, held: [UUID: Date] = [:],
    family: @escaping (WorkItem) -> [WorkItem] = { [$0] }
  ) -> [TaskSection] {
    // Sections come in the order of their rank, tasks inside them in the order of their key.
    typealias Place = (rank: Int, title: String, key: Double)
    func open(_ task: WorkItem) -> [WorkItem] {
      family(task).filter { !$0.done || held[$0.id] != nil }
    }
    let (today, tomorrow, dayAfter, nextWeek) = (day(0), day(1), day(2), day(7))
    func place(_ date: Date?, none: String) -> Place {
      guard let date else { return (5, none, 0) }
      let key = date.timeIntervalSinceReferenceDate
      if date < today { return (0, "Overdue", key) }
      if date < tomorrow { return (1, "Today", key) }
      if date < dayAfter { return (2, "Tomorrow", key) }
      return date < nextWeek ? (3, "Next 7 days", key) : (4, "Later", key)
    }

    let find: (WorkItem) -> Place
    switch order {
    case .match, .newest:
      return tasks.isEmpty ? [] : [TaskSection(title: "", tasks: tasks)]
    case .project:
      let places = Dictionary(
        data.projects.enumerated().map { ($1.id, ($0, $1.name)) },
        uniquingKeysWith: { first, _ in first })
      let inbox = (places.count, "Inbox")
      find = {
        let place = $0.projectID.flatMap { places[$0] } ?? inbox
        return (place.0, place.1, 0)
      }
    case .important:
      find = {
        open($0).contains(where: \.important) ? (0, "Important", 0) : (1, "Everything else", 0)
      }
    case .scheduled:
      find = { place(open($0).compactMap(\.start).min(), none: "Not scheduled") }
    case .deadline:
      find = { place(open($0).compactMap(self.dueDate).min(), none: "No deadline") }
    case .untouched:
      // Three weeks is also when a task starts to need attention.
      let stale = calendar.date(byAdding: .day, value: -21, to: minute)!
      let recent = calendar.date(byAdding: .day, value: -7, to: minute)!
      find = {
        // Finishing a step means the task was worked on, so done ones count here.
        let date = family($0).map { held[$0.id] ?? $0.touched }.max()!
        let key = date.timeIntervalSinceReferenceDate
        if date <= stale { return (0, "Three weeks or longer", key) }
        return date <= recent ? (1, "One to three weeks", key) : (2, "Less than a week", key)
      }
    case .shortest:
      find = {
        let key = Double($0.minutes)
        if key <= 15 { return (0, "Up to 15 minutes", key) }
        if key <= 30 { return (1, "Up to 30 minutes", key) }
        return key <= 60 ? (2, "Up to an hour", key) : (3, "More than an hour", key)
      }
    case .list:
      let titles = Dictionary(
        data.sync.sources.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
      find = {
        if let title = $0.listID.flatMap({ titles[$0] }) { return (0, title, 0) }
        // Which list it is in is only known on the device that syncs it.
        return $0.reminderID == nil ? (2, "Added in KronPal", 0) : (1, "Other reminders", 0)
      }
    }

    // Tasks in the same place stay newest first.
    let sorted = tasks.enumerated().map { (index: $0, task: $1, place: find($1)) }.sorted {
      let (a, b) = ($0.place, $1.place)
      if a.rank != b.rank { return a.rank < b.rank }
      if a.title != b.title {
        let order = a.title.localizedStandardCompare(b.title)
        return order == .orderedSame ? a.title < b.title : order == .orderedAscending
      }
      return (a.key, $0.index) < (b.key, $1.index)
    }
    var sections: [TaskSection] = []
    var rank: Int?
    for item in sorted {
      if rank == item.place.rank, sections.last?.title == item.place.title {
        sections[sections.count - 1].tasks.append(item.task)
      } else {
        sections.append(TaskSection(title: item.place.title, tasks: [item.task]))
        rank = item.place.rank
      }
    }
    return sections
  }

  /// The line below a task's title, about what the list is sorted by.
  func detail(_ task: WorkItem, by order: TaskOrder) -> String? {
    guard !task.done, current?.id != task.id else { return status(task) }
    // An overdue task has its line in red, which needs the reason next to it.
    let overdue = overdue(task) ? deadlineLabel(task).map { " · " + $0 } ?? "" : ""
    switch order {
    case .scheduled: return slotLabel(task).map { $0 + overdue } ?? status(task)
    case .deadline: return deadlineLabel(task) ?? status(task)
    case .untouched:
      let sameYear = calendar.isDate(task.touched, equalTo: today, toGranularity: .year)
      let format = Date.FormatStyle.dateTime.month().day()
      return "Last changed " + task.touched.formatted(sameYear ? format : format.year()) + overdue
    case .match, .project, .newest, .important, .shortest, .list: return status(task)
    }
  }
}

/// A list with its sections as one flat list, so a task keeps its row when it moves to another one.
enum ListLine: Identifiable {
  case title(String, count: Int, section: Int)
  case task(WorkItem)
  var id: String {
    switch self {
    case .title(let title, _, let section): "title:\(section):" + title
    case .task(let task): task.id.uuidString
    }
  }
  static func lines(_ sections: [TaskSection]) -> [ListLine] {
    sections.enumerated().flatMap { i, section in
      (section.title.isEmpty
        ? [] : [ListLine.title(section.title, count: section.tasks.count, section: i)])
        + section.tasks.map(ListLine.task)
    }
  }
}
struct SectionTitle: View {
  let title: String
  let count: Int
  var body: some View {
    HStack(spacing: 6) {
      Text(title).fontWeight(.medium).lineLimit(1)
      Text("\(count)").foregroundStyle(KP.secondary)
    }.font(.system(size: 14)).padding(.leading, 11).padding(.top, 12).padding(.bottom, 3)
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }
}
/// The line the done tasks hide behind. Once they are shown, it also has their order.
struct DoneLine: View {
  @Environment(Store.self) private var store
  let count: Int
  let isOpen: Bool
  let toggle: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      Button(action: toggle) {
        HStack(spacing: 8) {
          Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .font(.system(size: 11, weight: .semibold)).frame(width: 16)
          Text("\(count) done").font(.system(size: 13))
          Spacer(minLength: 0)
        }.frame(height: 28).contentShape(Rectangle())
      }.buttonStyle(.plain).help(isOpen ? "Hide done tasks" : "Show done tasks")
      if isOpen, count > 1 {
        Menu {
          Picker(
            "Sort done tasks by",
            selection: Binding(
              get: { store.data.doneOrder },
              set: { new in
                withAnimation(KP.motion(.smooth(duration: 0.3))) { store.data.doneOrder = new }
              })
          ) {
            ForEach(DoneOrder.allCases, id: \.self) {
              Label($0.name, systemImage: $0.icon).tag($0)
            }
          }.pickerStyle(.inline)
        } label: {
          Label(store.data.doneOrder.name, systemImage: "arrow.up.arrow.down")
            .font(.system(size: 13)).labelStyle(.titleAndIcon)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .help("Sort done tasks in all lists")
          .accessibilityLabel("Sort done tasks by " + store.data.doneOrder.name)
      }
    }.foregroundStyle(KP.secondary).padding(.horizontal, 11)
  }
}
struct OrderMenu: View {
  @Binding var order: TaskOrder
  let choices: [TaskOrder]
  var body: some View {
    Menu {
      Picker(
        "Sort by",
        selection: Binding(
          get: { order },
          set: { new in withAnimation(KP.motion(.smooth(duration: 0.3))) { order = new } })
      ) {
        ForEach(choices, id: \.self) { Label($0.name, systemImage: $0.icon).tag($0) }
      }.pickerStyle(.inline)
    } label: {
      Label(order.name, systemImage: "arrow.up.arrow.down")
        .font(.system(size: 14, weight: .medium)).labelStyle(.titleAndIcon)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.horizontal, 14)
      .frame(height: 32).background(KP.raised, in: Capsule())
      .help("Sort the list").accessibilityLabel("Sort by " + order.name)
  }
}
