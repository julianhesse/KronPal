import ActivityKit
import UIKit

/// Keeps the Live Activity the same as the timer.
final class TimerIsland {
  /// How long the finished task and what comes next stay in the Dynamic Island.
  private static let farewell = Duration.seconds(25)
  private var activity: Activity<TimerActivity>?
  private var shown: TimerActivity.ContentState?
  private var ending: Task<Void, Never>?
  /// Events the user does not want to be reminded of any more.
  private var dismissed: Set<UUID> = []
  private var found = false

  func dismissLeave(_ event: UUID?, _ store: Store) {
    if let event = event ?? store.leavingSoon?.event.id { dismissed.insert(event) }
  }

  func update(_ store: Store) {
    if !found {
      found = true
      // From before the app was last closed.
      activity = Activity<TimerActivity>.activities.first {
        $0.activityState == .active || $0.activityState == .stale
      }
      shown = activity?.content.state
    }
    let ahead = store.clock.read().timeIntervalSinceNow
    guard
      let state = TimerActivity.ContentState(
        store, ahead: abs(ahead) < 1 ? 0 : ahead, dismissedLeaves: dismissed)
    else { return end() }
    // Only worth showing when there was a timer.
    if state.focused != nil, activity == nil { return }
    if state.isSame(as: shown) {
      // Time alone can change what it shows.
      guard let activity, let stale = activity.content.staleDate, stale <= .now else { return }
    }
    shown = state
    let content = ActivityContent(state: state, staleDate: state.stale(after: .now))
    if state.focused == nil {
      ending?.cancel()
      ending = nil
    }
    if let activity, activity.activityState == .active || activity.activityState == .stale {
      send(content, to: activity)
      if state.focused != nil { endSoon(activity, content) }
    } else if ActivityAuthorizationInfo().areActivitiesEnabled {
      // Fails in the background, unless a button outside of the app was pressed. Then the next
      // update tries again.
      activity = try? Activity.request(attributes: TimerActivity(), content: content)
      if activity == nil { shown = nil }
    }
  }

  private func send(
    _ content: ActivityContent<TimerActivity.ContentState>, to activity: Activity<TimerActivity>
  ) {
    nonisolated(unsafe) let activity = activity
    Task { await activity.update(content) }
  }
  /// Leaves room to start the next task from there. Afterwards it only stays on the Lock Screen.
  private func endSoon(
    _ activity: Activity<TimerActivity>, _ content: ActivityContent<TimerActivity.ContentState>
  ) {
    guard ending == nil else { return }
    nonisolated(unsafe) let activity = activity
    let time = UIApplication.shared.beginBackgroundTask()
    ending = Task { [weak self] in
      try? await Task.sleep(for: Self.farewell)
      if !Task.isCancelled {
        await activity.end(content, dismissalPolicy: .after(.now + 300))
        self?.activity = nil
        self?.ending = nil
      }
      UIApplication.shared.endBackgroundTask(time)
    }
  }
  private func end() {
    shown = nil
    ending?.cancel()
    ending = nil
    guard let activity else { return }
    self.activity = nil
    nonisolated(unsafe) let old = activity
    Task { await old.end(nil, dismissalPolicy: .immediate) }
  }
}
