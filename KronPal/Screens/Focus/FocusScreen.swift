import SwiftUI

struct FocusScreen: View {
  @Environment(Store.self) private var store
  @FocusState private var timerFocused: Bool
  #if os(macOS)
    @Environment(\.openWindow) private var openWindow
  #endif

  private var picking: Bool { store.current == nil || store.choosing }

  var body: some View {
    GeometryReader { geo in
      let panel = min(380, max(320, geo.size.width * 0.32))
      let scale = min(1, geo.size.height / 950, (geo.size.width - panel) / 600)
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          Text("Focus").font(.system(size: 28)).frame(maxWidth: .infinity).frame(height: 36)
            #if os(macOS)
              .overlay(alignment: .trailing) { pipButton.padding(.trailing, 20) }
            #endif
            .padding(.top, 19 * scale)
          DayStrip().padding(.horizontal, 48 * scale).padding(.top, 29 * scale)
          if let task = store.current, !picking {
            dial(scale).padding(.top, 58 * scale)
            TimerControls().padding(.top, 40 * scale)
            VStack(spacing: 5) {
              Text(task.title).font(.system(size: 20, weight: .medium)).lineLimit(2)
                .help(task.title)
              Text(status).font(.system(size: 15)).foregroundStyle(KP.secondary)
              PillButton(title: "Switch task", icon: "arrow.left.arrow.right") {
                store.chooseFocus()
              }.padding(.top, 14 * scale).help("Pick another task. The timer goes on until then.")
            }.multilineTextAlignment(.center).padding(.horizontal, 24).padding(.top, 36 * scale)
            Spacer(minLength: 0)
          } else {
            FocusPicker().padding(.top, 34 * scale)
          }
        }.frame(maxWidth: .infinity).contentShape(Rectangle())
          .onTapGesture { timerFocused = true }
          .focusable(!picking).focusEffectDisabled().focused($timerFocused)
          .onKeyPress(.space) {
            guard !picking else { return .ignored }
            store.toggleTimer()
            return .handled
          }
          .onAppear { timerFocused = true }
          .onChange(of: store.current?.id) { timerFocused = true }
          .onChange(of: picking) { timerFocused = !picking }
          .onDisappear { store.leaveFocus() }
        FocusPanel().frame(width: panel)
      }
    }.background(KP.canvas)
  }

  #if os(macOS)
    @ViewBuilder private var pipButton: some View {
      let pip = FocusPip.shared
      if store.current != nil {
        let label = pip.isOpen ? "Close Picture in Picture" : "Picture in Picture"
        Button {
          pip.toggle(store) { openWindow(id: "main") }
        } label: {
          Image(systemName: pip.isOpen ? "pip.exit" : "pip.enter").font(.system(size: 16))
            .frame(width: 36, height: 36).background(KP.raised, in: Circle())
            .contentShape(Circle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
      }
    }
  #endif

  private var status: String {
    if store.remaining < 0 { return "You’ve gone past your plan. Take your time." }
    return "\(Int(store.elapsed / 60)) of \(Int(store.planned / 60)) planned minutes done"
  }

  private func dial(_ scale: CGFloat) -> some View {
    let width = 22 * scale
    return ZStack {
      Circle().strokeBorder(KP.raised, lineWidth: width)
      Circle().inset(by: width / 2).trim(from: 0, to: store.fraction)
        .stroke(store.running ? KP.focus : KP.warning, lineWidth: width)
        .rotationEffect(.degrees(-90))
        .animation(KP.motion(.smooth(duration: 0.5)), value: store.planned)
        .animation(.easeOut(duration: 0.25), value: store.running)
      VStack(spacing: 5 * scale) {
        Text(store.timerText).font(.system(size: 92 * scale, weight: .bold))
          .monospacedDigit().tracking(scale).lineLimit(1).minimumScaleFactor(0.45)
          .contentTransition(.numericText())
          .animation(KP.motion(.snappy(duration: 0.3)), value: store.planned)
        Text(store.focusCaption)
          .font(.system(size: 18 * scale, weight: store.running ? .regular : .semibold))
          .foregroundStyle(store.running ? KP.secondary : KP.warning)
      }.frame(width: 310 * scale)
    }.frame(width: 400 * scale, height: 400 * scale)
  }
}

extension Store {
  var focusCaption: String {
    guard running else { return "Paused" }
    if remaining < 0 { return "Overtime" }
    return "until " + focusClockTime(now.addingTimeInterval(remaining))
  }
}
