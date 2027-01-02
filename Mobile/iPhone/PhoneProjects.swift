import SwiftUI

struct PhoneProjects: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  @State private var query = ""

  var body: some View {
    @Bindable var router = router
    NavigationStack(path: $router.path) {
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if query.isEmpty { projects } else { results }
        }.padding(.horizontal, 24).padding(.vertical, 16)
      }.background(KP.canvas).screenTitle("Projects")
        .searchable(text: $query, prompt: "Titles, notes, #tags and projects")
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { router.sheet = .settings }
              .tint(.white)
          }
          ToolbarItem(placement: .topBarTrailing) {
            Button("New project", systemImage: "plus") { router.sheet = .project(nil) }
              .tint(.white)
          }
        }
        .navigationDestination(for: PhonePlace.self) { place in
          switch place {
          case .inbox: PhoneInbox()
          case .archive: PhoneArchive()
          case .project(let id): PhoneProject(id: id)
          }
        }
    }
  }
  @ViewBuilder private var projects: some View {
    row("Inbox", color: KP.secondary, count: store.inbox.openCount, detail: nil, to: .inbox)
    ForEach(store.activeProjects) { project in
      let progress = store.progress(project)
      row(
        project.name, color: project.color.ink, count: progress.total - progress.done,
        detail: project.deadline == nil ? nil : store.deadlineLine(project),
        to: .project(project.id))
    }
    if store.activeProjects.isEmpty {
      Text("Projects keep tasks that belong together. Add one with the plus.")
        .foregroundStyle(KP.secondary).padding(.top, 12)
    }
    if !store.data.archiveDates.isEmpty {
      NavigationLink(value: PhonePlace.archive) {
        Label("Archive", systemImage: "archivebox").font(.system(size: 15))
          .foregroundStyle(KP.secondary).padding(.horizontal, 16)
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .contentShape(Rectangle())
      }.buttonStyle(.plain)
    }
  }
  private func row(
    _ name: String, color: Color, count: Int, detail: String?, to place: PhonePlace
  ) -> some View {
    NavigationLink(value: place) {
      HStack(spacing: 14) {
        Circle().fill(color).frame(width: 12, height: 12)
        VStack(alignment: .leading, spacing: 2) {
          Text(name).font(.system(size: 17)).foregroundStyle(.white).lineLimit(1)
          if let detail { Text(detail).font(.system(size: 13)) }
        }
        Spacer(minLength: 4)
        Text(count, format: .number).monospacedDigit().accessibilityLabel("\(count) open")
        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
      }.foregroundStyle(KP.secondary).padding(.horizontal, 16).frame(minHeight: 56)
        .background(KP.surface, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  @ViewBuilder private var results: some View {
    let found = store.found(TaskSearch(text: query))
    if found.isEmpty { Text("No tasks found").foregroundStyle(KP.secondary) }
    LazyVStack(spacing: 8) {
      ForEach(found) { PhoneTaskRow(task: $0, subtitle: store.status($0) ?? store.place($0)) }
    }
  }
}

struct PhoneInbox: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  @State private var showsDone = false
  var body: some View {
    let inbox = store.inbox
    let (open, done) = inbox.split()
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        if open.isEmpty {
          Text("Nothing to sort. New tasks without a project land here.")
            .foregroundStyle(KP.secondary)
        }
        ForEach(store.inboxSections(open, in: inbox, by: store.data.inboxOrder)) { section in
          if !section.title.isEmpty { Text(section.title).padding(.top, 8) }
          ForEach(section.tasks) { PhoneBranch(task: $0) }
        }
        if !done.isEmpty {
          DoneRow(count: done.count, minutes: nil, color: KP.secondary, isOpen: $showsDone)
          if showsDone { ForEach(store.sortedDone(done)) { PhoneTaskRow(task: $0) } }
        }
      }.padding(.horizontal, 24).padding(.vertical, 16)
    }.background(KP.canvas).screenTitle("Inbox").toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("New task", systemImage: "plus") { router.sheet = .new(NewTask()) }
          .tint(.white)
      }
    }
  }
}

/// A task with its subtasks below.
struct PhoneBranch: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var body: some View {
    VStack(spacing: 6) {
      PhoneTaskRow(
        task: task, subtitle: store.status(task),
        trailing: store.current?.id == task.id
          ? store.lengthLabel(task)
          : store.ticked(task) ? KP.duration(spent) : nil)
      let children = store.children(task.id)
      if !children.isEmpty, !store.settled(task) {
        // Ends where tasks are each other's parents, which edits on two devices can lead to.
        VStack(spacing: 6) {
          ForEach(children.filter { $0.id != task.id && !isAbove($0) }) { child in
            AnyView(PhoneBranch(task: child))
          }
        }.indented()
      }
    }
  }
  private var spent: Int {
    let minutes = Int(store.invested(task.id) / 60)
    return minutes > 0 ? minutes : task.minutes
  }
  private func isAbove(_ child: WorkItem) -> Bool {
    store.parents(of: task).contains { $0.id == child.id }
  }
}

/// Stands for finished tasks until it is opened.
struct DoneRow: View {
  let count: Int
  let minutes: Int?
  let color: Color
  @Binding var isOpen: Bool
  var body: some View {
    Button {
      withAnimation(KP.motion(.smooth(duration: 0.25))) { isOpen.toggle() }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(color)
          .frame(width: 40)
        Text("\(count) done").font(.system(size: 17))
        Spacer()
        if let minutes { Text(KP.duration(minutes)).font(.system(size: 15)) }
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
          .rotationEffect(.degrees(isOpen ? 90 : 0))
      }.foregroundStyle(KP.secondary).padding(.trailing, 14).frame(height: 40)
        .background(KP.surface, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityValue(isOpen ? "Expanded" : "Collapsed")
  }
}

struct PhoneProject: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  @Environment(\.dismiss) private var dismiss
  let id: UUID
  @State private var folded: Set<UUID> = []
  @State private var doneShown: Set<UUID> = []
  /// A group that gets a name. Without one, a new group.
  @State private var naming: (group: TaskGroup?, isShown: Bool) = (nil, false)
  @State private var name = ""
  @State private var archiving = false

  var body: some View {
    if let project = store.activeProjects.first(where: { $0.id == id }) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Text(store.deadlineLine(project)).font(.system(size: 15)).foregroundStyle(KP.secondary)
            .frame(maxWidth: .infinity)
          progress(project)
          ForEach(project.groups) { group($0, in: project) }
          notes(project)
        }.padding(.horizontal, 24).padding(.bottom, 24)
      }.background(KP.canvas).screenTitle(project.name)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menu(project).tint(.white) } }
        .alert(
          naming.group == nil ? "New group" : "Rename group",
          isPresented: Binding { naming.isShown } set: { naming.isShown = $0 }
        ) {
          TextField("Name", text: $name)
          Button("Cancel", role: .cancel) {}
          Button("Save") { saveGroup(in: project) }
        }
        .confirmationDialog("Archive “\(project.name)”?", isPresented: $archiving) {
          Button("Archive project") {
            store.archive(project.id)
            router.path = []
          }
        } message: {
          Text("Nothing is deleted. You find it under Archive, below your projects.")
        }
    } else {
      Text("This project is not there any more.").foregroundStyle(KP.secondary)
    }
  }

  private func menu(_ project: Project) -> some View {
    Menu("Project options", systemImage: "ellipsis") {
      Button("New task", systemImage: "plus") {
        router.sheet = .new(NewTask(projectID: project.id))
      }
      Button("New group", systemImage: "folder.badge.plus") { rename(nil) }
      Button("Edit project", systemImage: "pencil") { router.sheet = .project(project) }
      Button("Start focus…", systemImage: "play.fill") {
        store.chooseFocus(in: FocusPlace(projectID: project.id))
      }
      Divider()
      Button("Archive project", systemImage: "archivebox") { archiving = true }
    }
  }

  private func progress(_ project: Project) -> some View {
    let summary = store.progress(project)
    let segments = min(40, summary.total)
    return VStack(alignment: .leading, spacing: 8) {
      line("Tasks done", "\(summary.done) of \(summary.total)")
      SegmentedBar(
        count: segments, value: Double(segments * summary.done) / Double(max(1, summary.total)),
        color: project.color.ink)
      line("Time invested", summary.investedLine).padding(.top, 6)
      SegmentedBar(count: 1, value: summary.invested / 60 / Double(max(1, summary.estimate)))
      if project.deadline != nil {
        Text(store.paceLine(project)).font(.system(size: 14)).foregroundStyle(KP.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
  private func line(_ title: String, _ value: String) -> some View {
    HStack {
      Text(title)
      Spacer(minLength: 4)
      Text(value).foregroundStyle(KP.secondary)
    }.font(.system(size: 16)).lineLimit(1).minimumScaleFactor(0.8)
  }

  @ViewBuilder private func group(_ group: TaskGroup, in project: Project) -> some View {
    let roots = store.roots(in: group.id)
    let done = roots.filter(store.settled)
    let open = roots.filter { !store.settled($0) }
    let minutes = Int(
      store.data.tasks.filter { $0.groupID == group.id }
        .reduce(0) { $0 + store.invested($1.id) } / 60)
    let isFolded = folded.contains(group.id)
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(KP.motion(.smooth(duration: 0.25))) {
          if folded.insert(group.id).inserted == false { folded.remove(group.id) }
        }
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
            .foregroundStyle(KP.secondary).rotationEffect(.degrees(isFolded ? -90 : 0))
          Text(group.name).font(.system(size: 18)).lineLimit(1)
          Spacer(minLength: 4)
          Text(
            "\(roots.count(where: \.done)) of \(roots.count)"
              + (minutes > 0 ? ", " + KP.duration(minutes) : "")
          ).font(.system(size: 14)).foregroundStyle(KP.secondary).fixedSize()
        }.frame(minHeight: 36).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(isFolded ? "Collapsed" : "Expanded")
        .contextMenu {
          Button("Rename group", systemImage: "pencil") { rename(group) }
          Button("Archive group", systemImage: "archivebox") { store.archive(group.id) }
            .disabled(project.groups.count < 2)
        }
      if !isFolded {
        VStack(alignment: .leading, spacing: 6) {
          if done.count == 1 { PhoneBranch(task: done[0]) }
          if done.count > 1 {
            let spent = Int(done.reduce(0) { $0 + store.invested($1.id) } / 60)
            DoneRow(
              count: done.count, minutes: spent > 0 ? spent : nil, color: project.color.ink,
              isOpen: Binding { doneShown.contains(group.id) } set: {
                if $0 { doneShown.insert(group.id) } else { doneShown.remove(group.id) }
              })
            if doneShown.contains(group.id) {
              ForEach(store.sortedDone(done)) { PhoneBranch(task: $0) }
            }
          }
          ForEach(open) { PhoneBranch(task: $0) }
          Button {
            router.sheet = .new(NewTask(projectID: project.id, groupID: group.id))
          } label: {
            Label("Add task", systemImage: "plus").font(.system(size: 15))
              .foregroundStyle(KP.secondary).frame(minHeight: 36).padding(.leading, 10)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }.indented()
      }
    }
  }

  @ViewBuilder private func notes(_ project: Project) -> some View {
    let notes = store.data.notes.filter { $0.projectID == project.id }
    if !notes.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text("Notes").font(.system(size: 18))
        ForEach(notes) { note in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "pencil").foregroundStyle(KP.secondary)
            Text(note.text)
            Spacer(minLength: 0)
          }.font(.system(size: 15)).padding(12)
            .background(KP.raised, in: RoundedRectangle(cornerRadius: 12))
            .contextMenu {
              Button("Delete", systemImage: "trash", role: .destructive) { store.deleteNote(note) }
            }
        }
      }
    }
  }

  private func rename(_ group: TaskGroup?) {
    name = group?.name ?? ""
    naming = (group, true)
  }
  private func saveGroup(in project: Project) {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, let p = store.data.projects.firstIndex(where: { $0.id == project.id })
    else { return }
    if let g = store.data.projects[p].groups.firstIndex(where: { $0.id == naming.group?.id }) {
      store.data.projects[p].groups[g].name = clean
    } else {
      store.data.projects[p].groups.append(TaskGroup(name: clean))
    }
  }
}
