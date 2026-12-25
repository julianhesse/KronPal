import SwiftUI

struct ProjectPanel: View {
  let project: Project
  let add: () -> Void
  @Environment(Store.self) private var store
  @State private var hovering = false
  @State private var linger = DoneLinger()
  var sessions: [AgendaItem] {
    store.upcoming.filter { item in
      switch item {
      case .task(let task): task.projectID == project.id
      case .block(let block, _): block.projectID == project.id
      case .event: false
      }
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 26) {
        VStack(alignment: .leading, spacing: 9) {
          Text("Time invested")
          chart
          Text(pace).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 8) {
          Text("Next sessions")
          let rows = linger.rows(sessions, store: store, make: AgendaItem.task).prefix(2)
          if rows.isEmpty { hint("No upcoming sessions") }
          ForEach(rows) { item in
            switch item {
            case .task(let task):
              TaskRow(
                task: task, subtitle: task.start.map(store.sessionLabel),
                title: task.title.replacingOccurrences(
                  of: "Practice problems, set", with: "Practice, set"),
                willToggle: {
                  linger.willToggle(task, at: rows.firstIndex { $0.id == task.id } ?? 0)
                })
            case .block(let block, let name): reserved(block, name)
            case .event: EmptyView()
            }
          }
        }
        VStack(alignment: .leading, spacing: 8) {
          let notes = store.data.notes.filter { $0.projectID == project.id }
          HStack {
            Text("Notes")
            Spacer()
            Button(action: add) { Image(systemName: "plus") }.buttonStyle(.plain)
              .opacity(hovering || notes.isEmpty ? 1 : 0).help("Add note")
          }
          if notes.isEmpty { Button("Add a note", action: add).font(.body) }
          ForEach(notes) { NoteRow(note: $0).padding(.vertical, -1.5) }
        }.contentShape(Rectangle()).onHover { hovering = $0 }
      }.font(.system(size: 16, weight: .regular)).padding(.horizontal, 20).padding(.vertical, 23)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(KP.surface)
  }
  private func reserved(_ block: TimeBlock, _ name: String) -> some View {
    let hue = store.color(block)
    return HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 0) {
        Text(name).font(.system(size: 14))
        Text(store.sessionLabel(block.start)).font(.system(size: 12))
      }
      Spacer(minLength: 2)
      Text(KP.duration(block.duration)).font(.system(size: 14))
    }.lineLimit(1).foregroundStyle(hue.ink).padding(.leading, 15).padding(.trailing, 11)
      .frame(height: 47).background(alignment: .leading) { hue.ink.opacity(0.7).frame(width: 4) }
      .background(hue.tint.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 10))
      .help("Time for " + name)
  }
  func hint(_ text: String) -> some View {
    Text(text).font(.system(size: 13)).foregroundStyle(KP.secondary)
  }
  var pace: String {
    let summary = store.progress(project)
    guard let date = project.deadline, let pace = summary.pace else {
      return "Set a deadline to see your daily pace."
    }
    if store.day(0, from: date) < store.today { return "The deadline has passed." }
    if summary.total == 0 { return "Add tasks to see your daily pace." }
    if summary.done == summary.total { return "All tasks complete." }
    if pace == 0 { return "You’ve reached the estimated time." }
    return "About \(pace) minute\(pace == 1 ? "" : "s") a day gets you to the "
      + (project.isExam ? "exam" : "deadline") + " in time."
  }
  var chart: some View {
    let dates = (-6...0).map { store.day($0) }
    let seconds = dates.map { store.projectSeconds(project.id, on: $0) }
    let peak = max(1, seconds.max() ?? 0)
    return VStack(alignment: .leading, spacing: 15) {
      hint(KP.duration(Int(seconds.reduce(0, +) / 60)) + " in the last 7 days")
      HStack(alignment: .bottom, spacing: 8) {
        ForEach(dates.indices, id: \.self) { i in
          let minutes = Int(seconds[i] / 60)
          VStack(spacing: 5) {
            if seconds[i] > 0 {
              Text(String(format: "%d:%02d", minutes / 60, minutes % 60)).font(.system(size: 11))
                .lineLimit(1).minimumScaleFactor(0.65)
            }
            RoundedRectangle(cornerRadius: 4).fill(seconds[i] > 0 ? KP.focus : KP.control)
              .frame(height: max(2, 100 * seconds[i] / peak))
            Text(dates[i].formatted(.dateTime.weekday(.abbreviated))).font(.system(size: 12))
              .foregroundStyle(i == 6 ? Color.white : KP.secondary).lineLimit(1).minimumScaleFactor(
                0.65)
          }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
            .accessibilityLabel(dates[i].formatted(.dateTime.weekday(.wide).month().day()))
            .accessibilityValue("\(minutes) minutes invested")
        }
      }
    }
  }
}
