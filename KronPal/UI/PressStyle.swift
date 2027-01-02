import SwiftUI

/// Gives a little under the pointer and springs back.
struct PressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Look(configuration: configuration)
  }
  private struct Look: View {
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    let configuration: Configuration
    var body: some View {
      let pressed = configuration.isPressed
      configuration.label
        .brightness(!enabled ? 0 : pressed ? -0.06 : hover ? 0.06 : 0)
        .opacity(enabled ? 1 : 0.4)
        .scaleEffect(pressed && KP.motion(.default) != nil ? 0.93 : 1)
        .animation(
          KP.motion(pressed ? .easeOut(duration: 0.08) : .spring(duration: 0.35, bounce: 0.5)),
          value: pressed
        )
        .animation(.easeOut(duration: 0.12), value: hover)
        .onPointer { hover = $0 }
    }
  }
}

extension View {
  /// Like `onHover`, also where there is no pointer.
  func onPointer(_ action: @escaping (Bool) -> Void) -> some View {
    #if os(watchOS)
      self
    #else
      onHover(perform: action)
    #endif
  }
}
