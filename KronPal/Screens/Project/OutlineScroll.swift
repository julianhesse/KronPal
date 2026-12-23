import SwiftUI

/// Scrolls the outline while something is dragged near its top or bottom edge.
///
/// It moves the list once per screen refresh, by an amount that depends only on time and on how
/// close the pointer is to the edge.
@Observable final class OutlineScroll {
  /// Whether a drag could scroll further in each direction. False when nothing is dragged.
  private(set) var up = false
  private(set) var down = false

  static func zone(_ height: CGFloat) -> CGFloat { min(64, height / 4) }
  /// Points per second for a pointer this far below the top. Negative scrolls up.
  static func speed(at y: CGFloat, height: CGFloat) -> CGFloat {
    let zone = zone(height)
    guard zone > 0 else { return 0 }
    func ramp(_ distance: CGFloat) -> CGFloat {
      let depth = min(1, max(0, 1 - distance / zone))
      return depth == 0 ? 0 : 40 + 860 * depth * depth
    }
    return ramp(height - y) - ramp(y)
  }

  #if os(macOS)
    @ObservationIgnored weak var view: NSView?
    /// Multiplies the speed, from the settings.
    @ObservationIgnored var factor: Double = 1
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: TimeInterval = 0
    /// Kept here because the clip view rounds to whole pixels, which would swallow slow speeds.
    @ObservationIgnored private var position: CGFloat?
    @ObservationIgnored private var onEnd: () -> Void = {}

    func begin(factor: Double, onEnd: @escaping () -> Void) {
      stop()
      self.factor = factor
      self.onEnd = onEnd
      last = ProcessInfo.processInfo.systemUptime
      link = view?.displayLink(target: self, selector: #selector(frame))
      link?.add(to: .main, forMode: .common)
    }
    private func stop() {
      link?.invalidate()
      link = nil
      position = nil
      if up { up = false }
      if down { down = false }
    }
    @objc private func frame() {
      // SwiftUI does not report a cancelled drag, but every drag ends with the button.
      guard NSEvent.pressedMouseButtons & 1 == 1, let window = view?.window else {
        stop()
        onEnd()
        return
      }
      let time = ProcessInfo.processInfo.systemUptime
      // A hiccup must not turn into a leap.
      advance(min(0.05, time - last), pointer: window.mouseLocationOutsideOfEventStream)
      last = time
    }
    /// One step, for a pointer in window coordinates.
    func advance(_ seconds: TimeInterval, pointer: NSPoint) {
      guard let scroll = view?.enclosingScrollView, let content = scroll.documentView else {
        return
      }
      let clip = scroll.contentView
      let end = max(0, content.frame.height - clip.bounds.height)
      let frame = scroll.convert(scroll.bounds, to: nil)
      let inside = pointer.x >= frame.minX && pointer.x <= frame.maxX
      let speed =
        inside ? Self.speed(at: frame.maxY - pointer.y, height: frame.height) : 0
      let from = speed == 0 ? clip.bounds.minY : position ?? clip.bounds.minY
      let to = speed == 0 ? from : min(end, max(0, from + speed * factor * seconds))
      position = speed == 0 ? nil : to
      if speed != 0, to != clip.bounds.minY {
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: to))
        scroll.reflectScrolledClipView(clip)
      }
      if up != (to > 0.5) { up = to > 0.5 }
      if down != (to < end - 0.5) { down = to < end - 0.5 }
    }
  #else
    func begin(factor: Double, onEnd: @escaping () -> Void) {}
  #endif
}

/// Marks the edges that scroll during a drag.
struct OutlineScrollHints: View {
  let scroll: OutlineScroll
  var body: some View {
    GeometryReader { geo in
      let height = OutlineScroll.zone(geo.size.height)
      VStack(spacing: 0) {
        hint("chevron.up", .top).frame(height: height).opacity(scroll.up ? 1 : 0)
        Spacer(minLength: 0)
        hint("chevron.down", .bottom).frame(height: height).opacity(scroll.down ? 1 : 0)
      }
    }.animation(.easeOut(duration: 0.15), value: scroll.up)
      .animation(.easeOut(duration: 0.15), value: scroll.down)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
  private func hint(_ icon: String, _ edge: Alignment) -> some View {
    LinearGradient(
      colors: [KP.canvas.opacity(0.9), .clear], startPoint: edge == .top ? .top : .bottom,
      endPoint: edge == .top ? .bottom : .top
    ).overlay(alignment: edge) {
      Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(KP.focus)
        .padding(6)
    }
  }
}

#if os(macOS)
  /// Sits inside the scrolling content to find the scroll view around it.
  struct OutlineScrollAnchor: NSViewRepresentable {
    let scroll: OutlineScroll
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      scroll.view = view
      return view
    }
    func updateNSView(_ view: NSView, context: Context) { scroll.view = view }
  }
#endif
