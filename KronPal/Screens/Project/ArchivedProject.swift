import SwiftUI

/// An archived project to look things up in. Changing it means bringing it back first.
struct ArchivedProject: View {
  let project: Project
  @Environment(Store.self) private var store
  var body: some View {
    let notes = store.data.notes.filter { $0.projectID == project.id }
    VStack(alignment: .leading, spacing: 24) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
          Text(project.name).font(.system(size: 29, weight: .light)).lineLimit(1).help(project.name)
          Text(summary).font(.system(size: 14)).foregroundStyle(KP.secondary)
        }
        Spacer(minLength: 8)
        PillButton(title: "Restore", icon: "arrow.uturn.backward", fill: KP.focus, ink: .black) {
          store.unarchive(project.id)
        }.fixedSize().help("Show this project and its open tasks again")
      }
      MarginScroll(margin: 32) {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(project.groups) { ArchivedGroup(group: $0, open: true) }
          if !notes.isEmpty {
            Text("Notes").font(.system(size: 16)).padding(.top, 16).padding(.leading, 10)
              .accessibilityAddTraits(.isHeader)
            ForEach(notes) { note in
              LinkedText(note.text).font(.system(size: 14)).textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 4)
            }
          }
        }.padding(.bottom, 40)
      }
    }.padding(.horizontal, 32).padding(.top, 20)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
  private var summary: String {
    let date = project.archived.map { "Archived on " + $0.formatted(date: .long, time: .omitted) }
    let minutes = Int(store.projectSeconds(project.id) / 60)
    return (date ?? "Archived") + (minutes > 0 ? " · " + KP.duration(minutes) + " invested" : "")
  }
}

/// A group whose tasks can be read, but not changed.
struct ArchivedGroup: View {
  let group: TaskGroup
  @State var open = false
  /// Shows a button to bring back just this group.
  var restore: (() -> Void)?
  @Environment(Store.self) private var store
  var body: some View {
    let roots = store.roots(in: group.id)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Button {
          open.toggle()
        } label: {
          HStack(spacing: 8) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(KP.secondary)
              .frame(width: 16)
            Text(group.name).font(.system(size: 16)).help(group.name)
            Spacer(minLength: 4)
            Text("\(roots.count(where: \.done)) of \(roots.count) done").font(.system(size: 13))
              .foregroundStyle(KP.secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(open ? "Hide tasks" : "Show tasks")
        if let restore {
          Button("Restore", action: restore).font(.system(size: 13))
            .accessibilityLabel("Restore " + group.name)
        }
      }.lineLimit(1).padding(.leading, 10).frame(height: 40)
      if open {
        ForEach(rows(roots, 0), id: \.item.id) { item, depth in
          row(item).padding(.leading, OutlineInset.left(depth))
        }
      }
    }
  }
  private func rows(_ items: [WorkItem], _ depth: Int) -> [(item: WorkItem, depth: Int)] {
    items.flatMap { [($0, depth)] + rows(store.children($0.id), depth + 1) }
  }
  private func row(_ task: WorkItem) -> some View {
    let spent = Int(store.invested(task.id) / 60)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(KP.secondary).accessibilityLabel(task.done ? "Done" : "Open")
        Text(task.title).lineLimit(1).help(task.title)
        Spacer(minLength: 4)
        if spent > 0 { Text(KP.duration(spent)).foregroundStyle(KP.secondary) }
      }.font(.system(size: 14)).frame(height: 28).accessibilityElement(children: .combine)
      if !task.notes.isEmpty || !task.tags.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          if !task.notes.isEmpty { LinkedText(task.notes).textSelection(.enabled) }
          if !task.tags.isEmpty { Text(task.tags.map { "#" + $0 }.joined(separator: "  ")) }
        }.font(.system(size: 13)).foregroundStyle(KP.secondary)
          .fixedSize(horizontal: false, vertical: true).padding(.leading, 26).padding(.bottom, 6)
      }
    }
  }
}
