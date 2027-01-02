#if os(iOS)
  import ActivityKit
  import AppIntents
  import SwiftUI
  import WidgetKit

  struct TimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
      ActivityConfiguration(for: TimerActivity.self) { context in
        ActivityCard(state: context.state).activityBackgroundTint(.black.opacity(0.85))
          .activitySystemActionForegroundColor(.white).widgetURL(PlanLink.focus.url)
      } dynamicIsland: { context in
        let state = context.state
        let phase = state.phase(at: .now)
        return DynamicIsland {
          DynamicIslandExpandedRegion(.leading) {
            ActivityMark(state: state, phase: phase, size: 48).padding(.leading, 4)
          }
          DynamicIslandExpandedRegion(.center) {
            Text(state.headline(phase)).font(.system(size: 15, weight: .medium)).lineLimit(1)
              .foregroundStyle(state.headlineColor(phase))
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
          }
          DynamicIslandExpandedRegion(.trailing) {
            // A countdown takes all the room it can get, or none.
            ActivityTime(state: state, phase: phase, isLarge: true)
              .frame(width: 76, alignment: .trailing).minimumScaleFactor(0.7)
          }
          DynamicIslandExpandedRegion(.bottom) {
            ActivityButtons(state: state, phase: phase, isIsland: true).padding(.top, 6)
          }
        } compactLeading: {
          ActivityMark(state: state, phase: phase, size: 22)
        } compactTrailing: {
          ActivityTime(state: state, phase: phase, isLarge: false)
        } minimal: {
          ActivityMark(state: state, phase: phase, size: 22)
        }.widgetURL(PlanLink.focus.url).keylineTint(phase.color(state))
      }.supplementalActivityFamilies([.small])
    }
  }

  extension TimerActivity.Phase {
    fileprivate func color(_ state: TimerActivity.ContentState) -> Color {
      switch self {
      case .running, .finished: KP.focus
      case .paused: KP.warning
      case .overtime: .white
      case .leave: Hue(rgb: state.leave?.hue ?? 0).tone.ink
      }
    }
  }
  extension TimerActivity.ContentState {
    fileprivate func headline(_ phase: TimerActivity.Phase) -> String {
      phase == .leave ? leave?.title ?? title : title
    }
    fileprivate func headlineColor(_ phase: TimerActivity.Phase) -> Color {
      switch phase {
      case .leave: phase.color(self)
      case .finished: .white
      default: Hue(rgb: hue).tone.ink
      }
    }
  }

  /// The ring of the timer, or a symbol for what else is going on.
  private struct ActivityMark: View {
    let state: TimerActivity.ContentState
    let phase: TimerActivity.Phase
    let size: CGFloat
    var body: some View {
      Group {
        switch phase {
        case .running, .paused, .overtime:
          CountdownRing(
            range: phase == .running ? state.range : nil,
            fraction: phase == .overtime ? 0 : state.fraction, color: phase.color(state),
            width: size > 30 ? 5 : 3.5)
        case .leave:
          symbol("calendar", ink: phase.color(state), fill: Hue(rgb: state.leave?.hue ?? 0).tone.tint)
        case .finished: symbol("checkmark", ink: .black, fill: KP.focus)
        }
      }.frame(width: size, height: size)
    }
    @ViewBuilder private func symbol(_ name: String, ink: Color, fill: Color) -> some View {
      if size > 30 {
        Image(systemName: name).font(.system(size: size * 0.42, weight: .medium))
          .foregroundStyle(ink).frame(width: size, height: size).background(fill, in: Circle())
      } else {
        Image(systemName: name).font(.system(size: 15, weight: .medium))
          .foregroundStyle(phase.color(state))
      }
    }
  }

  private struct ActivityTime: View {
    let state: TimerActivity.ContentState
    let phase: TimerActivity.Phase
    let isLarge: Bool
    var side = HorizontalAlignment.trailing
    var body: some View {
      if isLarge {
        VStack(alignment: side, spacing: 0) {
          time.font(.system(size: 24, weight: .semibold)).monospacedDigit()
          Text(caption).font(.system(size: 12)).foregroundStyle(KP.secondary)
        }.multilineTextAlignment(side == .leading ? .leading : .trailing).lineLimit(1).fixedSize(horizontal: false, vertical: true)
      } else {
        time.font(.system(size: 14, weight: .medium)).monospacedDigit()
          .multilineTextAlignment(.trailing).lineLimit(1).frame(width: 46, alignment: .trailing)
          .minimumScaleFactor(0.7)
      }
    }
    @ViewBuilder private var time: some View {
      Group {
        switch phase {
        case .running:
          if let end = state.end, state.endsUnseen {
            // Counts down to the end and then up, without being drawn again.
            Text(end, style: .timer)
          } else if let end = state.end {
            Text(timerInterval: Date.now...max(.now, end), countsDown: true, showsHours: false)
          }
        case .paused: Text(clock(state.left))
        case .overtime:
          if let end = state.end {
            Text("+\(Text(timerInterval: end...end.addingTimeInterval(86400), countsDown: false, showsHours: false))")
          }
        case .leave:
          if let leave = state.leave {
            if leave.leave <= .now {
              Text("Leave")
            } else {
              Text(timerInterval: Date.now...leave.leave, countsDown: true, showsHours: false)
            }
          }
        case .finished: Text(KP.duration(state.focused ?? 0))
        }
      }.foregroundStyle(phase.color(state))
    }
    private var caption: String {
      switch phase {
      case .running: state.end.map { "until " + KP.time(shown($0)) } ?? ""
      case .paused: "Paused"
      case .overtime: "Overtime"
      case .leave: state.leave.map { "starts at " + KP.time(shown($0.start)) } ?? ""
      case .finished: "focused"
      }
    }
    /// Only the demo has a clock of its own.
    private func shown(_ date: Date) -> Date { date.addingTimeInterval(state.ahead) }
    private func clock(_ seconds: Double) -> String {
      let n = Int(abs(seconds).rounded(.up))
      return (seconds < 0 ? "+" : "") + String(format: "%02d:%02d", n / 60, n % 60)
    }
  }

  private struct ActivityButtons: View {
    let state: TimerActivity.ContentState
    let phase: TimerActivity.Phase
    /// On the Lock Screen the pause button is in the ring.
    let isIsland: Bool
    var body: some View {
      HStack(spacing: 8) {
        switch phase {
        case .running, .paused:
          button(AdjustTimerIntent(-5, state.timer), "-5m", label: "Remove 5 minutes")
          if isIsland {
            button(
              ToggleTimerIntent(state.timer, pause: phase == .running), icon: phase == .running ? "pause.fill" : "play.fill",
              fill: KP.focus, ink: .black, label: phase == .running ? "Pause" : "Resume")
          }
          button(AdjustTimerIntent(5, state.timer), "+5m", label: "Add 5 minutes")
          done
        case .overtime:
          button(AdjustTimerIntent(5, state.timer), "+5m", label: "Add 5 minutes")
          done
        case .leave:
          let tone = Hue(rgb: state.leave?.hue ?? 0).tone
          if state.end != nil {
            button(
              PauseForLeaveIntent(state.timer, state.leave?.id), "Pause timer", icon: "pause.fill", fill: tone.tint,
              ink: tone.ink, label: "Pause timer")
          }
          button(DismissLeaveIntent(state.leave?.id), "Dismiss", label: "Dismiss")
        case .finished:
          if let next = state.next {
            let tone = Hue(rgb: next.hue).tone
            button(
              StartTaskIntent(next.id), "Start " + next.title, icon: "play.fill", fill: tone.tint,
              ink: tone.ink, label: "Start " + next.title)
          }
        }
      }
    }
    private var done: some View {
      button(
        FinishFocusIntent(state.timer), "Done", icon: isIsland && phase != .overtime ? nil : "checkmark",
        fill: KP.focusTint, ink: KP.focus, label: "Complete task")
    }
    private func button(
      _ intent: some AppIntent, _ title: String? = nil, icon: String? = nil,
      fill: Color = KP.raised, ink: Color = .white, label: String
    ) -> some View {
      Button(intent: intent) {
        HStack(spacing: 6) {
          if let icon { Image(systemName: icon) }
          if let title { Text(title).lineLimit(1) }
        }.font(.system(size: 14, weight: .medium)).foregroundStyle(ink).padding(.horizontal, 6)
          .frame(maxWidth: .infinity).frame(height: 38).background(fill, in: Capsule())
      }.buttonStyle(.plain).accessibilityLabel(label)
    }
  }

  /// In the Smart Stack of a paired Apple Watch.
  private struct SmallCard: View {
    let state: TimerActivity.ContentState
    let phase: TimerActivity.Phase
    var body: some View {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(state.headline(phase)).font(.system(size: 15)).lineLimit(1).foregroundStyle(.white)
          ActivityTime(state: state, phase: phase, isLarge: true, side: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if phase == .running || phase == .paused {
          Button(intent: ToggleTimerIntent(state.timer, pause: phase == .running)) {
            Image(systemName: phase == .running ? "pause.fill" : "play.fill").font(.title3)
              .foregroundStyle(.white).frame(width: 36, height: 36)
          }.buttonStyle(.plain).accessibilityLabel(phase == .running ? "Pause" : "Resume")
        }
      }.padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(tint)
    }
    private var tint: Color {
      switch phase {
      case .running, .finished, .overtime: KP.focusTint
      case .paused: KP.warningTint
      case .leave: Hue(rgb: state.leave?.hue ?? 0).tone.tint
      }
    }
  }

  /// On the Lock Screen.
  private struct ActivityCard: View {
    @Environment(\.activityFamily) private var family
    let state: TimerActivity.ContentState
    var body: some View {
      let phase = state.phase(at: .now)
      if family == .small { SmallCard(state: state, phase: phase) } else { large(phase) }
    }
    private func large(_ phase: TimerActivity.Phase) -> some View {
      VStack(spacing: 12) {
        HStack(spacing: 14) {
          ZStack {
            ActivityMark(state: state, phase: phase, size: 56)
            if phase == .running || phase == .paused {
              Button(intent: ToggleTimerIntent(state.timer, pause: phase == .running)) {
                Image(systemName: phase == .running ? "pause.fill" : "play.fill")
                  .font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                  .frame(width: 34, height: 34).background(KP.focus, in: Circle())
              }.buttonStyle(.plain).accessibilityLabel(phase == .running ? "Pause" : "Resume")
            }
          }
          Text(state.headline(phase)).font(.system(size: 16, weight: .medium)).lineLimit(2)
            .foregroundStyle(state.headlineColor(phase))
            .frame(maxWidth: .infinity, alignment: .leading)
          ActivityTime(state: state, phase: phase, isLarge: true)
        }
        if phase != .finished || state.next != nil {
          ActivityButtons(state: state, phase: phase, isIsland: false)
        }
      }.padding(16)
    }
  }
#endif
