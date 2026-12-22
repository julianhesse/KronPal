import SwiftUI

/// Sideways position of the calendar, measured in days from a fixed base day.
///
/// The fingers move it directly. Letting go picks one target day and glides there once, so
/// nothing can feed back into the position while it moves.
@Observable final class StripScroll {
  private(set) var days: Double = 0
  /// Columns that are at least partly visible run from `lower` to `upper + count - 1`.
  private(set) var lower = 0
  private(set) var upper = 0

  @ObservationIgnored var width: CGFloat = 100
  @ObservationIgnored var count = 7
  @ObservationIgnored var onBegin: () -> Void = {}
  @ObservationIgnored var onSettle: (Int) -> Void = { _ in }
  @ObservationIgnored private(set) var target: Double?
  @ObservationIgnored private var velocity: Double = 0
  @ObservationIgnored private var lastMove: TimeInterval = 0
  private enum Axis { case horizontal, vertical }
  @ObservationIgnored private var axis: Axis?
  @ObservationIgnored private var passedBegin = false
  @ObservationIgnored private var glide: (from: Double, velocity: Double, start: TimeInterval)?

  private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private func place(_ value: Double) {
    days = value
    let low = Int(floor(value + 1e-6))
    let high = Int(ceil(value - 1e-6))
    if lower != low { lower = low }
    if upper != high { upper = high }
  }
  func jump(to day: Int) {
    stop()
    place(Double(day))
  }
  func glide(to day: Int, animated: Bool) {
    guard animated, abs(Double(day) - days) > 1e-6 else {
      jump(to: day)
      onSettle(day)
      return
    }
    target = Double(day)
    glide = (days, velocity, uptime)
    velocity = 0
    #if os(macOS)
      startLink()
    #else
      jump(to: day)
      onSettle(day)
    #endif
  }
  private func stop() {
    target = nil
    glide = nil
    #if os(macOS)
      link?.invalidate()
      link = nil
    #endif
  }
  /// Critically damped spring: fast start, no overshoot, guaranteed end.
  func advance() {
    guard let glide, let target else { return }
    let t = uptime - glide.start
    let rate = 10.0
    let a = glide.from - target
    let value = target + (a + (glide.velocity + rate * a) * t) * exp(-rate * t)
    if t > 1.2 || (t > 0.1 && abs(value - target) * width < 0.4) {
      jump(to: Int(target))
      onSettle(Int(target))
    } else {
      place(value)
    }
  }
  /// The day to land on for a release at this speed (days per second).
  func landing(velocity: Double) -> Int {
    let reach = count == 1 ? 1.0 : 14.0
    let carry = min(reach, max(-reach, velocity * 0.3))
    var day = (days + carry).rounded()
    // A clear flick always turns at least one day.
    if abs(velocity) * width > 250 {
      day = velocity > 0 ? max(day, floor(days) + 1) : min(day, ceil(days) - 1)
    }
    if count == 1 { day = min(floor(days) + 1, max(ceil(days) - 1, day)) }
    return Int(day)
  }

  #if os(macOS)
    @ObservationIgnored weak var view: NSView?
    @ObservationIgnored private var link: CADisplayLink?

    private func startLink() {
      link?.invalidate()
      link = nil
      guard let view, view.window?.occlusionState.contains(.visible) == true else {
        // Nobody can see the glide, and display links do not run for hidden windows.
        let day = Int(target ?? days)
        jump(to: day)
        onSettle(day)
        return
      }
      link = view.displayLink(target: self, selector: #selector(frame))
      link?.add(to: .main, forMode: .common)
    }
    @objc private func frame() { advance() }

    /// Returns true when the event was sideways scrolling and must not reach the vertical scroll view.
    func handle(_ event: NSEvent) -> Bool {
      let (dx, dy) = (event.scrollingDeltaX, event.scrollingDeltaY)
      if !event.momentumPhase.isEmpty { return axis == .horizontal }
      if event.phase.isEmpty {
        // A mouse wheel has no phases: one notch, one day.
        guard abs(dx) > abs(dy) else { return false }
        onBegin()
        glide(to: Int((target ?? days).rounded()) + (dx < 0 ? 1 : -1), animated: true)
        return true
      }
      if event.phase.contains(.mayBegin) || event.phase.contains(.began) {
        axis = nil
        velocity = 0
        passedBegin = false
        // A finger on the trackpad catches a glide.
        if glide != nil { stop() }
      }
      if axis == nil, dx != 0 || dy != 0 {
        axis = abs(dx) > abs(dy) ? .horizontal : .vertical
        lastMove = uptime
        if axis == .horizontal { onBegin() } else { settle() }
      }
      if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
        let moved = axis == .horizontal
        if uptime - lastMove > 0.08 { velocity = 0 }
        if axis != .vertical { settle() }
        return moved && !passedBegin
      }
      guard axis == .horizontal else {
        if axis == nil { passedBegin = true }
        return false
      }
      let step = -Double(dx / width)
      let elapsed = max(1.0 / 240, uptime - lastMove)
      velocity = 0.6 * step / elapsed + 0.4 * velocity
      lastMove = uptime
      place(days + step)
      return true
    }
    private func settle() {
      let day = landing(velocity: velocity)
      if abs(Double(day) - days) > 1e-6 { glide(to: day, animated: true) }
    }
  #endif
}

#if os(macOS)
  /// Sees scroll events over the calendar before the vertical scroll view does.
  struct ScrollCatcher: NSViewRepresentable {
    let strip: StripScroll
    final class Catcher: NSView {
      var strip: StripScroll?
      private var monitor: Any?
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        strip?.view = self
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
          guard let self, let window = self.window, event.window === window, let strip = self.strip,
            window.attachedSheet == nil,
            self.bounds.contains(self.convert(event.locationInWindow, from: nil))
          else { return event }
          return strip.handle(event) ? nil : event
        }
      }
    }
    func makeNSView(context: Context) -> Catcher {
      let view = Catcher()
      view.strip = strip
      return view
    }
    func updateNSView(_ view: Catcher, context: Context) {}
  }
#endif
