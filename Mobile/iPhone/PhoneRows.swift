import SwiftUI

/// A task as a colored row. The circle ticks it off, the rest opens it.
struct PhoneTaskRow: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let task: WorkItem
  var subtitle: String?
  var trailing: String?
  var body: some View {
    let hue = store.color(task)
    let ticked = store.ticked(task)
    HStack(spacing: 8) {
      Button {
        store.toggleDone(task)
      } label: {
        DoneMark(
          done: ticked, color: hue.ink, size: 20, part: store.stepCount(of: task)?.part
        ).frame(width: 40, height: 44)
      }.buttonStyle(PressStyle())
        .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title)
      Button {
        router.sheet = .task(task)
      } label: {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
              if task.important {
                Image(systemName: "exclamationmark").font(.system(size: 13, weight: .bold))
                  .accessibilityLabel("Important")
              }
              Text(task.title).font(.system(size: 17)).lineLimit(1)
            }
            if let subtitle {
              Text(subtitle).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(store.overdue(task) ? KP.urgent : ticked ? KP.secondary : hue.ink)
            }
          }
          Spacer(minLength: 4)
          Text(trailing ?? KP.duration(task.minutes)).font(.system(size: 15)).lineLimit(1)
            .fixedSize()
        }.frame(maxHeight: .infinity).contentShape(Rectangle())
      }.buttonStyle(.plain)
    }.foregroundStyle(ticked ? KP.secondary : hue.ink).padding(.trailing, 14)
      .frame(height: subtitle == nil ? 40 : 52)
      .background(ticked ? KP.surface : hue.tint, in: RoundedRectangle(cornerRadius: 12))
      .animation(.easeOut(duration: 0.3), value: ticked)
      .contextMenu { TaskMenu(task: task) }
  }
}

struct TaskMenu: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let task: WorkItem
  var body: some View {
    if !store.ticked(task) {
      Button("Start focus", systemImage: "play.fill") { store.focus(on: task) }
      if task.start == nil {
        Button("Plan in the next free time", systemImage: "calendar.badge.plus") {
          store.undoable("Schedule") {
            store.update(task.id) { $0.start = store.freeSlot(task.minutes, except: task.id) }
          }
        }
      } else {
        Button("Move to tomorrow", systemImage: "arrow.right") { store.moveToTomorrow(task) }
        Button("Remove time", systemImage: "calendar.badge.minus") { store.removeTime(task) }
      }
    }
    Button("Edit", systemImage: "pencil") { router.sheet = .task(task) }
    Button("Delete", systemImage: "trash", role: .destructive) { store.delete(task) }
  }
}

/// An event from the calendar, which has nothing to tick off.
struct PhoneEventRow: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  let event: Appointment
  let subtitle: String
  var body: some View {
    let hue = store.color(event)
    Button {
      router.sheet = .event(event)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "calendar").font(.system(size: 18)).frame(width: 20)
        VStack(alignment: .leading, spacing: 1) {
          Text(event.title).font(.system(size: 17)).lineLimit(1)
          Text(subtitle).font(.system(size: 13)).lineLimit(1)
        }
        Spacer(minLength: 4)
        Text(store.leaveLabel(event)).font(.system(size: 15)).fixedSize()
      }.foregroundStyle(hue.ink).padding(.horizontal, 12).frame(height: 52)
        .background(hue.tint, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

extension View {
  /// Rows that belong to the one above, with a line along them.
  func indented() -> some View {
    padding(.leading, 20).overlay(alignment: .leading) { KP.control.frame(width: 2) }
      .padding(.leading, 20)
  }
  /// The large title in the middle of the bar at the top.
  func screenTitle(_ title: String) -> some View {
    navigationBarTitleDisplayMode(.inline).navigationTitle(title).toolbar {
      ToolbarItem(placement: .principal) {
        Text(title).font(.system(size: 28)).lineLimit(1).minimumScaleFactor(0.6)
          .accessibilityAddTraits(.isHeader)
      }
    }
  }
}
