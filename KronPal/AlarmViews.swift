import SwiftUI

/// A bell that keeps moving until the alarm is answered.
struct AlarmBell: View {
  let color: Color
  let side: CGFloat
  var body: some View {
    Image(systemName: "bell.fill").font(.system(size: side * 0.42, weight: .semibold))
      .symbolEffect(
        .wiggle, options: .repeat(.periodic(delay: 0.8)), isActive: KP.motion(.default) != nil
      )
      .foregroundStyle(.black).frame(width: side, height: side)
      .background(color, in: Circle()).accessibilityHidden(true)
  }
}

/// An outline that slowly fades in and out. With Reduce Motion it stays.
struct AlarmOutline: View {
  let color: Color
  let radius: CGFloat
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius).strokeBorder(color, lineWidth: 3)
    Group {
      if KP.motion(.default) == nil {
        shape
      } else {
        shape.phaseAnimator([1, 0.15]) { view, phase in
          view.opacity(phase)
        } animation: { _ in
          .easeInOut(duration: 0.7)
        }
      }
    }.allowsHitTesting(false)
  }
}

extension Store {
  var alarmColor: Color {
    guard let alarm, alarm.isStart else { return KP.warning }
    return task(alarm.taskID).map { color($0).ink } ?? block(alarm.taskID).map { color($0).ink }
      ?? KP.focus
  }
}

/// The alarm inside the main window. Other apps are covered by picture in picture.
struct AlarmBanner: View {
  @Environment(Store.self) private var store
  var body: some View {
    if let alarm = store.alarm, let name = store.alarmName {
      HStack(spacing: 14) {
        AlarmBell(color: store.alarmColor, side: 40)
        VStack(alignment: .leading, spacing: 1) {
          Text(store.alarmTitle + " · " + store.alarmDetail).font(.system(size: 12))
            .foregroundStyle(KP.secondary)
          Text(name).font(.system(size: 15, weight: .medium)).lineLimit(1).help(name)
        }
        Spacer(minLength: 8)
        if alarm.isStart {
          PillButton(title: "Start", icon: "play.fill", fill: KP.focus, ink: .black) {
            store.startAlarm()
          }
        } else {
          PillButton(title: "Done", icon: "checkmark", fill: KP.focus, ink: .black) {
            store.complete()
          }
          PillButton(title: "+5m", fill: KP.control) { store.extendFocus(5) }
        }
        PillButton(title: "Snooze \(Store.snoozeMinutes)m", fill: KP.control) {
          store.snoozeAlarm()
        }
        Button {
          store.dismissAlarm()
        } label: {
          Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss alarm")
      }.padding(12).background(KP.raised, in: RoundedRectangle(cornerRadius: 16))
        .overlay { AlarmOutline(color: store.alarmColor, radius: 16) }
        .frame(maxWidth: 620)
    }
  }
}
