#if os(watchOS)
  import AppIntents
  import SwiftUI
  import WidgetKit

  @main struct WatchGlances: WidgetBundle {
    var body: some Widget {
      TimerComplication()
      NextComplication()
    }
  }

  /// The timer on the watch face and in the Smart Stack.
  struct TimerComplication: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "timer", provider: PlanProvider(topic: .timer, step: 60)) { entry in
        TimerComplicationView(entry: entry).widgetURL(PlanLink.focus.url)
      }.configurationDisplayName("Timer").description("The time left for the task in focus.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular])
    }
  }
  private struct TimerComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry
    var body: some View {
      let store = entry.store
      let color = store.running ? KP.focus : KP.warning
      switch family {
      case .accessoryRectangular:
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            if let task = store.current {
              Text(task.title).font(.system(size: 15)).lineLimit(1)
              CountdownText(entry: entry).font(.system(size: 24, weight: .semibold))
                .monospacedDigit().foregroundStyle(color).widgetAccentable()
              bar(color)
            } else if let next = store.nextItems.compactMap(store.taskToStart).first {
              Text("Up next").font(.system(size: 14)).foregroundStyle(.secondary)
              Text(next.title).font(.system(size: 17, weight: .medium)).lineLimit(2)
                .foregroundStyle(store.color(next).ink).widgetAccentable()
            } else {
              Text("KronPal").font(.headline)
              Text("No timer running").foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          if store.current != nil {
            Button(intent: ToggleTimerIntent(store.timerID, pause: store.running)) {
              Image(systemName: store.running ? "pause.fill" : "play.fill").font(.title3)
            }.buttonStyle(.plain).accessibilityLabel(store.running ? "Pause" : "Resume")
          }
        }.containerBackground(KP.focusTint, for: .widget)
      default:
        ZStack {
          if store.current == nil {
            Image(systemName: "timer").font(.title2)
          } else {
            CountdownRing(
              range: entry.timerRange, fraction: store.fraction, color: color, width: 5)
            Text((store.remaining < 0 ? "+" : "") + "\(Int(ceil(abs(store.remaining) / 60)))")
              .font(.system(size: 16, weight: .semibold))
          }
        }.widgetAccentable().containerBackground(.clear, for: .widget)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            store.current == nil
              ? "No timer running"
              : store.timerText + (store.remaining < 0 ? " over" : " left"))
      }
    }
    @ViewBuilder private func bar(_ color: Color) -> some View {
      if let range = entry.timerRange, entry.store.remaining > 0 {
        ProgressView(timerInterval: range, countsDown: false) {
          EmptyView()
        } currentValueLabel: {
          EmptyView()
        }.tint(color)
      } else {
        ProgressView(value: 1 - entry.store.fraction).tint(color)
      }
    }
  }

  /// What comes next, with how full the day is.
  struct NextComplication: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "next", provider: PlanProvider(topic: .leave, step: 60)) { entry in
        NextComplicationView(entry: entry).widgetURL(PlanLink.overview.url)
      }.configurationDisplayName("Next").description("What comes next and how full the day is.")
        .supportedFamilies([.accessoryRectangular, .accessoryInline])
    }
  }
  private struct NextComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry
    var body: some View {
      let store = entry.store
      let event = store.nextEvent?.event
      if family == .accessoryInline {
        Text(
          event.map { store.leaveLabel($0) + ", " + $0.title }
            ?? store.next.map { KP.time($0.start) + " " + $0.label } ?? "Nothing planned")
      } else {
        let tone = event.map { store.color($0) } ?? store.next.map { store.color($0) }
        VStack(alignment: .leading, spacing: 3) {
          Text(event?.title ?? store.next?.label ?? "Nothing else planned")
            .font(.system(size: 15, weight: .semibold)).lineLimit(1)
          if let event {
            Text(store.leaveLabel(event)).font(.system(size: 14)).lineLimit(1)
          } else if let next = store.next {
            Text(store.sessionLabel(next.start)).font(.system(size: 14)).lineLimit(1)
          }
          LoadBar(store: store, spacing: 2, height: 6, empty: .white.opacity(0.25))
            .padding(.top, 3)
        }.foregroundStyle(tone?.ink ?? .white)
          .frame(maxWidth: .infinity, alignment: .leading)
          .containerBackground(tone?.tint ?? KP.raised, for: .widget)
      }
    }
  }
#endif
