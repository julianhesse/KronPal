import SwiftUI

struct PillButton: View {
  var title: String
  var icon: String? = nil
  var fill: Color = KP.raised
  var ink: Color = .white
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon { Image(systemName: icon) }
        if !title.isEmpty { Text(title) }
      }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 14).frame(height: 32)
        .foregroundStyle(ink).background(fill, in: Capsule())
    }.buttonStyle(PressStyle())
  }
}

struct SegmentedBar: View {
  var count: Int
  var value: Double
  var color: Color = KP.focus
  var body: some View {
    HStack(spacing: 4) {
      ForEach(0..<max(1, count), id: \.self) { i in
        GeometryReader { g in
          RoundedRectangle(cornerRadius: 2).fill(KP.control).overlay(alignment: .leading) {
            Rectangle().fill(color).frame(width: g.size.width * min(1, max(0, value - Double(i))))
          }.clipShape(RoundedRectangle(cornerRadius: 2))
        }
      }
    }.frame(height: 10).animation(KP.motion(.smooth(duration: 0.5)), value: value)
  }
}

struct TimerControls: View {
  @Environment(Store.self) var store
  var body: some View {
    HStack(spacing: 16) {
      Button {
        store.adjust(-5)
      } label: {
        round(Text("-5m"))
      }.accessibilityLabel("Remove 5 minutes")
      Button {
        store.toggleTimer()
      } label: {
        Image(systemName: store.running ? "pause.fill" : "play.fill").font(.title2)
          .contentTransition(.symbolEffect(.replace))
          .animation(KP.motion(.snappy(duration: 0.25)), value: store.running)
          .foregroundStyle(.black).frame(width: 64, height: 64).background(KP.focus, in: Circle())
      }.accessibilityLabel(store.running ? "Pause" : "Resume")
      Button {
        store.adjust(5)
      } label: {
        round(Text("+5m"))
      }.accessibilityLabel("Add 5 minutes")
      Button {
        store.complete()
      } label: {
        round(Image(systemName: "checkmark"))
      }.help("Complete").accessibilityLabel("Complete task")
    }.buttonStyle(PressStyle()).font(.system(size: 14, weight: .medium))
      .disabled(store.current == nil)
  }
  private func round(_ label: some View) -> some View {
    label.frame(width: 48, height: 48).background(KP.raised, in: Circle()).contentShape(Circle())
  }
}
struct CapacityView: View {
  @Environment(Store.self) var store
  var date: Date
  var body: some View {
    let c = store.capacity(on: date)
    let total = store.data.closeMinute - store.data.openMinute
    let hours = max(1, Int(ceil(Double(total) / 60)))
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 2) {
        Text(KP.duration(c.minutes) + " planned")
        Spacer(minLength: 0)
        Text(
          c.over
            ? KP.duration(c.excess) + " into your buffer"
            : KP.duration(c.limit - c.minutes) + " still free"
        ).foregroundStyle(c.over ? KP.warning : KP.secondary)
      }.lineLimit(1).minimumScaleFactor(0.8)
      HStack(spacing: 4) {
        ForEach(0..<hours, id: \.self) { i in
          GeometryReader { g in
            let x = Double(i) / Double(hours)
            let width = g.size.width
            let fill = min(1, max(0, (Double(c.minutes) / Double(total) - x) * Double(hours)))
            let safe = min(1, max(0, (0.8 - x) * Double(hours)))
            ZStack(alignment: .leading) {
              if safe > 0 {
                Rectangle().fill(KP.control)
              } else {
                RoundedRectangle(cornerRadius: 2).strokeBorder(
                  KP.control, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
              }
              Rectangle().fill(KP.warning).frame(width: width * fill)
              Rectangle().fill(KP.focus).frame(width: width * min(fill, safe))
            }.clipShape(RoundedRectangle(cornerRadius: 2))
          }
        }
      }.frame(height: 10).animation(KP.motion(.smooth(duration: 0.4)), value: c.minutes)
      if !c.over {
        Text("The last " + KP.duration(total - c.limit) + " stays open as buffer").font(
          .system(size: 12)
        ).foregroundStyle(KP.secondary)
      }
      if let m = store.suggestion(on: date) {
        let tomorrow = store.calendar.isDate(m.target, inSameDayAs: store.day(1))
        let name = tomorrow ? "tomorrow" : m.target.formatted(.dateTime.weekday(.wide))
        VStack(alignment: .leading, spacing: 10) {
          Text(
            "Today is filling up. Moving \(m.task.title) to \(name) "
              + (m.clears
                ? "keeps your buffer free." : "gives you \(KP.duration(m.relief)) back.")
          )
          .fixedSize(horizontal: false, vertical: true)
          HStack {
            PillButton(title: "Move to " + name, fill: KP.warning, ink: .black) { store.move(m) }
            PillButton(title: "Keep it", fill: KP.control) { store.keep(date) }
          }.lineLimit(1).minimumScaleFactor(0.75)
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background(
          KP.warningTint, in: RoundedRectangle(cornerRadius: 14))
      }
    }.font(.system(size: 14))
  }
}
