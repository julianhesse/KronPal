import SwiftUI

func focusClockTime(_ date: Date) -> String {
  let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
  return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}

extension Appointment {
  func focusTime(_ store: Store) -> String {
    let leave = store.leaveTime(self)
    return focusRange(start, end, store)
      + (leave < start ? " · Leave at " + focusClockTime(leave) : "")
  }
}

private func focusRange(_ start: Date, _ end: Date, _ store: Store) -> String {
  let day =
    store.calendar.isDate(start, inSameDayAs: store.today)
    ? "" : start.formatted(.dateTime.month(.abbreviated).day()) + " · "
  return day + focusClockTime(start) + "–" + focusClockTime(end)
}

struct FocusPanel: View {
  enum Page: String, CaseIterable { case now = "Now", history = "History" }
  @Environment(Store.self) var store
  @State var page = Page.now
  /// Kept here with the note draft, so that switching pages loses neither.
  @State private var timeEditor = TimeEditor()
  @Namespace private var picker
  @State private var draft = ""
  @State private var linger = DoneLinger()
  @FocusState private var writing: Bool

  var body: some View {
    VStack(spacing: 0) {
      pages.padding(.horizontal, 20).padding(.top, 21)
      switch page {
      case .now: nowPage
      case .history: FocusHistory().environment(timeEditor)
      }
    }.background(KP.surface)
  }

  private var pages: some View {
    HStack(spacing: 0) {
      ForEach(Page.allCases, id: \.self) { p in
        Button {
          page = p
        } label: {
          Text(p.rawValue).frame(maxWidth: .infinity).frame(height: 26)
            .foregroundStyle(page == p ? .white : KP.secondary)
            .background {
              if page == p {
                Capsule().fill(KP.control).matchedGeometryEffect(id: "page", in: picker)
              }
            }.contentShape(Capsule())
        }.accessibilityAddTraits(page == p ? .isSelected : [])
      }
    }.animation(KP.motion(.snappy(duration: 0.25)), value: page)
      .padding(3).background(KP.raised, in: Capsule()).buttonStyle(.plain)
      .font(.system(size: 13, weight: .medium))
  }

  private var nowPage: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 26) {
          if let task = store.current {
            VStack(alignment: .leading, spacing: 8) {
              Text("Working on")
              let mins = Int(ceil(abs(store.remaining) / 60))
              TaskRow(
                task: task, subtitle: store.project(task.projectID)?.name ?? "Inbox",
                trailing: KP.duration(mins) + (store.remaining < 0 ? " over" : " left")
              ).help(task.title)
              FocusNotes(task: task).id(task.id)
              if !store.children(task.id).isEmpty {
                FocusChildren(parent: task.id, depth: 0)
                  .padding(.leading, 20).overlay(alignment: .leading) { KP.control.frame(width: 2) }
                  .padding(.leading, 18)
              }
              // A new one for each task, so nothing typed or suggested ends up at another.
              BreakDown(task: task).id(task.id)
            }
          }
          VStack(alignment: .leading, spacing: 8) {
            Text("Next")
            let rows = linger.rows(store.nextItems, store: store, make: AgendaItem.task).prefix(3)
            if rows.isEmpty { Text("Nothing else scheduled").foregroundStyle(KP.secondary) }
            ForEach(rows) { item in
              switch item {
              case .task(let task):
                TaskRow(
                  task: task, subtitle: focusRange(item.start, item.end, store),
                  willToggle: {
                    linger.willToggle(task, at: rows.firstIndex { $0.id == task.id } ?? 0)
                  },
                  start: task.id == store.nextTask?.id ? { store.start(task) } : nil
                )
                .help(task.title).contextMenu {
                  if !task.done { Button("Start focus") { store.start(task) } }
                }
              case .event(let event): eventRow(event)
              case .block(let block, let name): blockRows(block, name)
              }
            }
          }
          VStack(alignment: .leading, spacing: 8) {
            Text("Notes for later")
            ForEach(store.data.notes.filter { $0.projectID == nil }) { note in
              NoteRow(note: note).padding(.vertical, -1.5)
            }
            HStack(spacing: 10) {
              Image(systemName: "plus").foregroundStyle(KP.secondary)
              TextField(
                "Quick note", text: $draft,
                prompt: Text("Write down a thought, keep going").foregroundStyle(KP.secondary)
              )
              .textFieldStyle(.plain).focused($writing)
              .onSubmit {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                  withAnimation(KP.motion(.smooth(duration: 0.25))) { store.addNote(text) }
                }
                draft = ""
                writing = true
                Task { @MainActor in
                  await Task.yield()
                  proxy.scrollTo("capture", anchor: .bottom)
                }
              }
            }.font(.system(size: 13)).padding(.horizontal, 13).frame(height: 38)
              .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(writing ? KP.focus : KP.control)
              }
              .id("capture")
          }
        }.font(.system(size: 15, weight: .regular)).padding(.horizontal, 20).padding(.vertical, 24)
      }
    }
  }

  /// Time set aside, with the tasks to do in it once it has begun.
  private func blockRows(_ block: TimeBlock, _ name: String) -> some View {
    let hue = store.color(block)
    let list = block.id.uuidString
    let open = block.start <= store.minute ? store.openTasks(in: block).prefix(3) : []
    let rows = linger.rows(Array(open), in: list, store: store) { $0 }
    return VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 0) {
        Text(name).font(.system(size: 14))
        Text(focusRange(block.start, block.end, store)).font(.system(size: 12))
      }.lineLimit(1).foregroundStyle(hue.ink).padding(.leading, 15).padding(.trailing, 11)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .background(alignment: .leading) { hue.ink.opacity(0.7).frame(width: 4) }
        .background(hue.tint.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 10))
        .help("Time for " + name)
      ForEach(rows) { task in
        TaskRow(
          task: task,
          willToggle: {
            linger.willToggle(task, in: list, at: rows.firstIndex { $0.id == task.id } ?? 0)
          },
          start: task.id == store.nextTask?.id ? { store.start(task) } : nil
        ).help(task.title).padding(.leading, 14).contextMenu {
          if !task.done { Button("Start focus") { store.start(task) } }
        }
      }
    }
  }

  private func eventRow(_ event: Appointment) -> some View {
    HStack(spacing: 10) {
      Image(systemName: "circle").font(.system(size: 16))
      VStack(alignment: .leading, spacing: 0) {
        Text(event.title).font(.system(size: 14))
        Text(focusRange(event.start, event.end, store)).font(.system(size: 12))
      }
      Spacer(minLength: 0)
      if let leave = store.leaveText(event) {
        Text(leave).font(.system(size: 13)).fixedSize()
      }
    }.lineLimit(1).padding(.horizontal, 11).frame(height: 46).foregroundStyle(
      store.color(event).ink
    )
    .background(store.color(event).tint, in: RoundedRectangle(cornerRadius: 10))
    .help(event.title + " · " + event.focusTime(store))
  }
}

private struct FocusChildren: View {
  @Environment(Store.self) var store
  let parent: UUID
  let depth: Int
  var body: some View {
    VStack(spacing: 5) {
      ForEach(store.children(parent)) { child in
        TaskRow(task: child).help(child.title).reorderable(child)
          .contextMenu { MoveButtons(task: child).environment(store) }
        if !store.children(child.id).isEmpty {
          FocusChildren(parent: child.id, depth: depth + 1).padding(.leading, depth < 3 ? 14 : 0)
        }
      }
    }
  }
}
