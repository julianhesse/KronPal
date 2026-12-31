import SwiftUI

struct Sidebar: View {
  @Environment(Store.self) var store
  @State private var adding = false
  @State fileprivate var archiveShown = false
  @State fileprivate var deleting: Project?
  func row(
    _ title: String, _ screen: Screen, _ icon: String? = nil, _ project: Project? = nil,
    count: Int? = nil
  ) -> some View {
    HStack(spacing: 10) {
        if let icon {
          Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(
            store.screen == screen ? KP.focus : .white
          ).frame(width: 18)
        }
        if let project {
          Circle().fill(project.color.ink).frame(width: 10, height: 10).frame(width: 18)
        }
        Text(title).lineLimit(1)
        Spacer()
        if let count {
          Text("\(count)").font(.system(size: 12)).foregroundStyle(KP.secondary)
            .contentTransition(.numericText(value: Double(count)))
            .animation(KP.motion(.snappy), value: count)
        }
      }.padding(.horizontal, 9).frame(height: 32).background(
        store.screen == screen ? KP.control : .clear, in: RoundedRectangle(cornerRadius: 8)
      ).contentShape(Rectangle())
      // Not a button, because a button would swallow the drag.
      .onTapGesture { store.screen = screen }
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction { store.screen = screen }
  }
  var body: some View {
    VStack(spacing: 2) {
      row("Overview", .overview, "calendar").modifier(OpensCalendar())
      row("Focus", .focus, "timer")
      row("Search", .search, "magnifyingglass").help("Search everything (⌘K)")
      let waiting = store.inbox.split().open.count(where: store.waits)
      row("Inbox", .inbox, "tray", count: waiting > 0 ? waiting : nil)
      HStack {
        Text("Projects")
        Spacer()
        Button {
          adding = true
        } label: {
          Image(systemName: "plus").frame(width: 20, height: 20)
        }.help("New project")
      }
      .font(.system(size: 13)).foregroundStyle(KP.secondary).padding(.horizontal, 7).padding(
        .top, 18
      ).padding(.bottom, 4)
      MarginScroll(margin: 12) {
        VStack(spacing: 2) {
          ForEach(store.activeProjects) { p in
            let open = store.tasks(in: p).count { $0.parentID == nil && store.waits($0) }
            row(p.name, .project(p.id), nil, p, count: open).planDrag(.project(p.id))
              .contextMenu {
              Button("Start focus…") { store.chooseFocus(in: FocusPlace(projectID: p.id)) }
              Button("Reserve time") { store.reserveAndShow(p.id) }
              Button("Archive project") { store.archive(p.id) }
              Button("Delete project…", role: .destructive) { deleting = p }
            }
          }
          archive
        }
      }
      SidebarTimer()
    }.buttonStyle(.plain).font(.system(size: 14)).padding(.horizontal, 12).padding(.bottom, 12)
      .padding(.top, 56).frame(width: 232).background(KP.surface)
      .confirmationDialog(
        "Delete “\(deleting?.name ?? "")”?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { project in
        Button("Delete project", role: .destructive) { store.deleteProject(project.id) }
      } message: { _ in
        Text("Its tasks, notes and invested time will be deleted too. This can’t be undone.")
      }
      .sheet(isPresented: $adding) { NewProject() }
  }
}
/// A view of its own, so that it starts empty each time it opens.
private struct NewProject: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var color = Hue.blue
  @State private var due = false
  @State private var deadline: Date?
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("New project").font(.title2)
      TextField("Project name", text: $name)
      ColorPalette(selection: color) { color = $0 }
      Toggle("Set deadline", isOn: $due)
      if due {
        DatePicker(
          "Deadline",
          selection: Binding(get: { deadline ?? store.today }, set: { deadline = $0 }),
          displayedComponents: .date)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Create") {
          let project = store.addProject(
            name, color: color, deadline: due ? deadline ?? store.today : nil)
          store.screen = .project(project.id)
          dismiss()
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 410)
  }
}
extension Sidebar {
  /// Archived projects, behind one line below the others.
  @ViewBuilder fileprivate var archive: some View {
    let projects = store.archivedProjects
    if !projects.isEmpty {
      Button {
        archiveShown.toggle()
      } label: {
        HStack(spacing: 10) {
          Image(systemName: archiveShown ? "chevron.down" : "chevron.right")
            .font(.system(size: 11, weight: .semibold)).frame(width: 18)
          Text("Archived")
          Spacer()
          Text("\(projects.count)").font(.system(size: 12))
        }.font(.system(size: 13)).foregroundStyle(KP.secondary).padding(.horizontal, 9)
          .frame(height: 32).contentShape(Rectangle())
      }.help(archiveShown ? "Hide archived projects" : "Show archived projects")
      if archiveShown {
        ForEach(projects) { p in
          row(p.name, .project(p.id), nil, p).opacity(store.screen == .project(p.id) ? 1 : 0.6)
            .contextMenu {
              Button("Restore project") { store.unarchive(p.id) }
              Button("Delete project…", role: .destructive) { deleting = p }
            }
        }
      }
    }
  }
}
