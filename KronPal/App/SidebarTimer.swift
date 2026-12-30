import SwiftUI

/// A plain check that gets its circle once the task is done.
private struct TimerCheck: View {
  let done: Bool
  var body: some View {
    ZStack {
      Circle().fill(KP.focus).frame(width: 22, height: 22)
        .scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
      Image(systemName: "checkmark").bold().foregroundStyle(done ? .black : .white)
        .scaleEffect(done ? 0.8 : 1)
    }.frame(width: 24, height: 24)
      .animation(KP.motion(.spring(duration: 0.35, bounce: 0.5)), value: done)
      .burst(KP.focus, on: done ? 1 : 0).contentShape(Rectangle())
  }
}
/// The running timer. Once its task is done, the card stays for a moment to show the tick.
struct SidebarTimer: View {
  @Environment(Store.self) var store
  /// The finished task whose moment is over.
  @State private var left: UUID?
  @State private var glows = 0
  private static let linger = Duration.seconds(1.6)

  private var finished: WorkItem? {
    guard store.current == nil, let last = store.lastCompleted, last.id != left,
      let task = store.task(last.id), store.ticked(task)
    else { return nil }
    return task
  }
  var body: some View {
    VStack(spacing: 0) {
      if store.screen != .focus, let task = store.current ?? finished {
        card(task, done: store.current == nil)
          .transition(
            KP.motion(.default) == nil
              ? .opacity : .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
      }
    }
    .onChange(of: finished?.id) { _, id in
      if id != nil, KP.motion(.default) != nil { glows += 1 }
    }
    .task(id: store.lastCompleted?.id) {
      left = nil
      guard let id = store.lastCompleted?.id else { return }
      try? await Task.sleep(for: Self.linger)
      guard !Task.isCancelled else { return }
      withAnimation(KP.motion(.smooth(duration: 0.35))) { left = id }
    }
  }
  private func card(_ task: WorkItem, done: Bool) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text(done ? "Done" : store.timerText).font(.system(size: 24, weight: .bold))
          .monospacedDigit().foregroundStyle(KP.focus)
          .contentTransition(.opacity)
          .animation(KP.motion(.easeOut(duration: 0.2)), value: done)
        Spacer()
        Button {
          store.toggleTimer()
        } label: {
          // Keeps the pause sign while it fades out.
          Image(systemName: store.running || done ? "pause.fill" : "play.fill").frame(
            width: 24, height: 24
          ).contentShape(Rectangle())
        }.help(store.running ? "Pause" : "Resume")
          .accessibilityLabel(store.running ? "Pause" : "Resume")
          .opacity(done ? 0 : 1).accessibilityHidden(done)
          .animation(.easeOut(duration: 0.15), value: done)
        Button {
          store.complete()
        } label: {
          TimerCheck(done: done)
        }.help("Complete").accessibilityLabel(done ? "Completed" : "Complete task")
      }.buttonStyle(PressStyle())
      Text(task.title).lineLimit(1)
      GeometryReader { g in
        // Without a session nothing is left, so finishing fills the bar.
        Capsule().fill(KP.control).overlay(alignment: .leading) {
          Capsule().fill(KP.focus).frame(width: g.size.width * (1 - store.fraction))
            .animation(KP.motion(.smooth(duration: 0.4)), value: store.planned)
        }
      }.frame(height: 4)
    }.padding(14)
      .background {
        let shape = RoundedRectangle(cornerRadius: 14)
        shape.fill(KP.focusTint).keyframeAnimator(initialValue: 0.0, trigger: glows) {
          view, glow in
          view.overlay { shape.fill(KP.focus.opacity(0.28 * glow)) }
        } keyframes: { _ in
          CubicKeyframe(1, duration: 0.15)
          CubicKeyframe(0, duration: 0.7)
        }
      }
      .onTapGesture { store.screen = .focus }
      // Nothing left to press while it says goodbye.
      .allowsHitTesting(!done)
  }
}
