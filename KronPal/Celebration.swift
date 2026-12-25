import SwiftUI

/// Something bigger than a task that was just finished.
struct Celebration: Identifiable, Equatable {
  enum Milestone: String { case group, project }
  let id = UUID()
  let milestone: Milestone
  let projectID: UUID
  let groupID: UUID?
  let name: String
  let tasks: Int
}

extension Store {
  /// What completing this task finished, nil when there is more to do. Subtasks do not count, like
  /// everywhere else, and neither does a single task, because then every tick would be a party.
  func celebration(for item: WorkItem) -> Celebration? {
    guard item.done, item.parentID == nil, let project = project(item.projectID) else { return nil }
    let all = data.tasks.filter {
      $0.projectID == project.id && $0.parentID == nil && habit($0) == nil
    }
    func finished(_ tasks: [WorkItem]) -> Bool { tasks.count > 1 && tasks.allSatisfy(\.done) }
    if finished(all) {
      return Celebration(
        milestone: .project, projectID: project.id, groupID: item.groupID, name: project.name,
        tasks: all.count)
    }
    let tasks = all.filter { $0.groupID == item.groupID }
    guard finished(tasks), let group = project.groups.first(where: { $0.id == item.groupID })
    else { return nil }
    return Celebration(
      milestone: .group, projectID: project.id, groupID: group.id, name: group.name,
      tasks: tasks.count)
  }
}

/// Shows the celebration on top of any screen and takes it away again. Never blocks a click.
struct CelebrationOverlay: View {
  @Environment(Store.self) private var store
  var body: some View {
    ZStack(alignment: .top) {
      if let celebration = store.celebration {
        let color = store.project(celebration.projectID)?.color.ink ?? KP.focus
        if celebration.milestone == .project, KP.motion(.default) != nil {
          Confetti(color: color).id(celebration.id)
        }
        CelebrationCard(
          celebration: celebration, color: color,
          minutes: Int(store.projectSeconds(celebration.projectID) / 60)
        ).id(celebration.id).padding(.top, 24)
          .transition(
            KP.motion(.default) == nil ? .opacity : .move(edge: .top).combined(with: .opacity))
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .allowsHitTesting(false)
      .animation(.spring(duration: 0.45, bounce: 0.3), value: store.celebration)
      .task(id: store.celebration?.id) {
        guard let celebration = store.celebration else { return }
        AccessibilityNotification.Announcement(celebration.title).post()
        try? await Task.sleep(for: .seconds(celebration.milestone == .project ? 4.5 : 2.8))
        guard !Task.isCancelled else { return }
        store.celebration = nil
      }
  }
}

extension Celebration {
  var title: String { milestone == .project ? "You finished \(name)" : "Finished \(name)" }
}

struct CelebrationCard: View {
  let celebration: Celebration
  let color: Color
  let minutes: Int
  var body: some View {
    let big = celebration.milestone == .project
    let time = big && minutes > 0 ? ", " + KP.duration(minutes) + " invested" : ""
    HStack(spacing: big ? 16 : 12) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: big ? 34 : 24))
        .foregroundStyle(color).popIn(color)
      VStack(alignment: .leading, spacing: 2) {
        Text(celebration.title).font(.system(size: big ? 20 : 15, weight: .medium)).lineLimit(1)
        Text("All \(celebration.tasks) tasks complete" + time).font(.system(size: 13))
          .foregroundStyle(KP.secondary)
      }
    }.padding(.vertical, big ? 18 : 12).padding(.leading, big ? 20 : 16)
      .padding(.trailing, big ? 26 : 20)
      .background(KP.raised, in: RoundedRectangle(cornerRadius: big ? 20 : 14))
      .overlay {
        RoundedRectangle(cornerRadius: big ? 20 : 14).strokeBorder(color.opacity(0.35))
      }
      .frame(maxWidth: 520).accessibilityElement(children: .combine)
  }
}

/// Paper in the color of the project. It flies out from the card and floats down once.
struct Confetti: View {
  let color: Color
  static let duration = 4.0
  @State private var start = Date()
  @State private var pieces = (0..<110).map { _ in Piece() }

  struct Piece {
    let angle = Double.random(in: -Double.pi...0)
    let speed = Double.random(in: 250...1_500)
    let fall = Double.random(in: 130...260)
    let size = CGSize(width: .random(in: 5...8), height: .random(in: 8...13))
    let spin = Double.random(in: -5...5)
    let flip = Double.random(in: 4...10)
    let sway = Double.random(in: 6...20)
    let phase = Double.random(in: 0...(2 * .pi))
    let shade = Int.random(in: 0..<4)
    let round = Int.random(in: 0..<4) == 0

    /// Thrown fast, then slowed down by the air until only the fall is left.
    func offset(at t: Double) -> CGPoint {
      let thrown = (1 - exp(-3 * t)) / 3
      return CGPoint(
        x: cos(angle) * speed * thrown + sway * (sin(phase + 3 * t) - sin(phase)),
        y: sin(angle) * speed * 0.45 * thrown + fall * (t - thrown))
    }
  }

  var body: some View {
    TimelineView(.animation) { timeline in
      let t = timeline.date.timeIntervalSince(start)
      Canvas { context, size in
        guard t >= 0, t < Self.duration else { return }
        let shades = [color, color.opacity(0.6), .white, KP.focus]
        for piece in pieces {
          let offset = piece.offset(at: t)
          var layer = context
          layer.opacity = min(1, (Self.duration - t) / 1.2)
          layer.translateBy(x: size.width / 2 + offset.x, y: 60 + offset.y)
          layer.rotate(by: .radians(piece.phase + piece.spin * t))
          layer.scaleBy(x: 1, y: cos(piece.phase + piece.flip * t))
          let rect = CGRect(
            x: -piece.size.width / 2, y: -piece.size.height / 2, width: piece.size.width,
            height: piece.round ? piece.size.width : piece.size.height)
          layer.fill(
            piece.round ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 1.5),
            with: .color(shades[piece.shade]))
        }
      }
    }.accessibilityHidden(true)
  }
}
