import SwiftUI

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
