import SwiftUI

/// Everything about when a task is done: its time, its deadline and whether it comes back.
struct WhenFields: View {
  @Environment(Store.self) private var store
  @Binding var draft: TaskDraft
  /// Shows free times to pick from.
  var picking = false
  var body: some View {
    let canRepeat = draft.canRepeat(in: store)
    let reminder = store.task(draft.taskID).flatMap { store.isSyncedReminder($0) ? $0 : nil }
    VStack(alignment: .leading, spacing: 8) {
      ScheduleFields(draft: $draft, picking: picking)
      // The rhythm says when a habit is due.
      if !canRepeat || draft.rhythm == nil {
        Divider()
        HStack {
          if let reminder {
            Text("Deadline")
            Spacer()
            Text(
              reminder.deadline.map {
                $0.formatted(date: .abbreviated, time: .omitted)
                  + (store.dueTime(reminder).map { ", " + $0 } ?? "")
              } ?? "None")
          } else {
            Toggle("Deadline", isOn: $draft.due)
            Spacer()
            if draft.due {
              DatePicker("Deadline", selection: $draft.deadline, displayedComponents: .date)
                .labelsHidden()
            }
          }
        }.frame(minHeight: 22)
      }
      if canRepeat {
        Divider()
        RepeatFields(draft: $draft)
      }
    }
  }
}
/// When a task is planned, or a button to plan it.
struct ScheduleFields: View {
  @Environment(Store.self) private var store
  @Binding var draft: TaskDraft
  /// Shows free times to pick from.
  @State var picking = false
  /// The day whose times are shown. The others stay closed.
  @State private var section: TimeSection.Day?
  var body: some View {
    if draft.scheduled {
      HStack {
        DatePicker("Date", selection: $draft.start, displayedComponents: .date).labelsHidden()
        Spacer()
        Button {
          draft.scheduled = false
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).foregroundStyle(.secondary).help("Remove time")
          .accessibilityLabel("Remove time")
      }
      HStack(spacing: 6) {
        DatePicker("Start", selection: $draft.start, displayedComponents: .hourAndMinute)
          .labelsHidden()
        Text("–")
        DatePicker(
          "End",
          selection: Binding(
            get: { draft.end }, set: { draft.setEnd($0, calendar: store.calendar) }),
          displayedComponents: .hourAndMinute
        ).labelsHidden()
        Spacer()
        Text(KP.duration(draft.length)).foregroundStyle(.secondary)
      }
    } else {
      Button {
        withAnimation(KP.motion(.smooth(duration: 0.2))) { picking.toggle() }
      } label: {
        HStack {
          Label("Add time", systemImage: "clock")
          Spacer()
          Image(systemName: picking ? "chevron.up" : "chevron.down").font(.system(size: 11))
            .foregroundStyle(.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if picking { options }
    }
  }

  private var options: some View {
    let minutes = draft.validEstimate ?? 30
    let sections = store.timeOptions(
      minutes, project: draft.projectID, group: draft.groupID, except: draft.taskID)
    // Today, unless it is full already.
    let open = section ?? sections.first { !$0.options.isEmpty }?.id
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(sections) { section in
        let isOpen = section.id == open && !section.options.isEmpty
        Button {
          withAnimation(KP.motion(.smooth(duration: 0.2))) { self.section = section.id }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
              .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
            Text(section.id.rawValue).fontWeight(.medium)
            Spacer(minLength: 4)
            if section.options.isEmpty { Text("No free time") }
          }.foregroundStyle(isOpen ? .primary : .secondary).frame(height: 26)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(section.options.isEmpty)
          .accessibilityAddTraits(isOpen ? .isSelected : [])
        if isOpen {
          ForEach(section.options, id: \.self) { option in
            let end = option.start.addingTimeInterval(Double(minutes) * 60)
            TimeOptionButton(
              title: KP.time(option.start) + "–" + KP.time(end),
              day: section.id == .later ? store.dayName(option.start) : nil, block: option.block
            ) { plan(option.start, minutes) }
          }
        }
      }
      TimeOptionButton(title: "Other time…") {
        let free = store.isFree(draft.start, minutes, except: draft.taskID)
        plan(free ? draft.start : store.freeSlot(minutes, except: draft.taskID), minutes)
      }.padding(.top, 4)
    }
  }
  private func plan(_ start: Date, _ minutes: Int) {
    draft.length = minutes
    draft.start = start
    draft.scheduled = true
    picking = false
  }
}

private struct TimeOptionButton: View {
  let title: String
  var day: String?
  var block: String?
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let day {
          Text(day)
          Spacer(minLength: 4)
        }
        if let block { Text(block).foregroundStyle(.secondary) }
        Text(title).monospacedDigit().layoutPriority(1)
        if day == nil { Spacer(minLength: 0) }
      }.lineLimit(1).padding(.horizontal, 9).frame(height: 26)
        .background(
          .quaternary.opacity(hovering ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 6)
        ).contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovering = $0 }
      .help(block.map { "In the time set aside for " + $0 } ?? "")
  }
}
