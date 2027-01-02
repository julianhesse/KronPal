import SwiftUI

/// The circle that ticks a task off.
struct DoneMark: View {
  let done: Bool
  let color: Color
  var size: CGFloat = 16
  var weight = Font.Weight.regular
  /// Share of the subtasks that are done, drawn along the circle. Nil without subtasks.
  var part: Double?
  @State private var hover = false
  var body: some View {
    ZStack {
      Image(systemName: "circle").opacity(done ? 0 : (part ?? 0) > 0 ? 0.35 : 1).overlay {
        if let part, part > 0, !done {
          Circle().inset(by: size * 0.11).trim(from: 0, to: part)
            .stroke(color, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(KP.motion(.smooth(duration: 0.35)), value: part)
        }
      }
      Image(systemName: "checkmark").font(.system(size: size / 2, weight: .bold))
        .opacity(hover && !done ? 0.7 : 0)
      Image(systemName: "checkmark.circle.fill").scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
    }.font(.system(size: size, weight: weight)).foregroundStyle(color)
      .animation(KP.motion(.spring(duration: 0.35, bounce: 0.5)), value: done)
      .animation(.easeOut(duration: 0.12), value: hover)
      .burst(color, on: done ? 1 : 0)
      // Easier to hit than the circle alone, without taking more room.
      .padding(7).contentShape(Rectangle()).onPointer { hover = $0 }.padding(-7)
  }
}

/// Dots that fly out from the edge and disappear. Nothing is drawn at 0 and 1.
private struct BurstShape: Shape {
  var progress: Double
  func path(in rect: CGRect) -> Path {
    guard progress > 0, progress < 1 else { return Path() }
    let side = min(rect.width, rect.height)
    let distance = side * (0.5 + 0.45 * progress)
    var path = Path()
    for i in 0..<8 {
      let angle = Double(i) / 8 * 2 * .pi - .pi / 2
      let size = side * (i.isMultiple(of: 2) ? 0.16 : 0.11) * sin(.pi * progress)
      path.addEllipse(
        in: CGRect(
          x: rect.midX + cos(angle) * distance - size / 2,
          y: rect.midY + sin(angle) * distance - size / 2, width: size, height: size))
    }
    return path
  }
}
private struct Burst: ViewModifier {
  let color: Color
  let count: Int
  @State private var fired = 0
  func body(content: Content) -> some View {
    content.overlay {
      Color.clear.keyframeAnimator(initialValue: 0.0, trigger: fired) { view, progress in
        view.overlay { BurstShape(progress: progress).fill(color) }
      } keyframes: { _ in
        MoveKeyframe(0)
        CubicKeyframe(0.75, duration: 0.25)
        CubicKeyframe(1, duration: 0.25)
      }.allowsHitTesting(false).accessibilityHidden(true)
    }.onChange(of: count) { old, new in
      if new > old, KP.motion(.default) != nil { fired += 1 }
    }
  }
}
/// Springs in with a burst when it appears.
private struct PopIn: ViewModifier {
  let color: Color
  @State private var shown = false
  func body(content: Content) -> some View {
    content.scaleEffect(shown || KP.motion(.default) == nil ? 1 : 0.55)
      .burst(color, on: shown ? 1 : 0)
      .onAppear {
        withAnimation(KP.motion(.spring(duration: 0.5, bounce: 0.45))) { shown = true }
      }
  }
}
extension View {
  /// Fires whenever the count goes up.
  func burst(_ color: Color, on count: Int) -> some View {
    modifier(Burst(color: color, count: count))
  }
  func popIn(_ color: Color) -> some View { modifier(PopIn(color: color)) }
}
