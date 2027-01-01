import SwiftUI

/// A block on the calendar being moved or stretched. It changes only when the drag ends.
@Observable final class BlockDrag {
  enum Mode { case move, top, bottom }
  /// The time of a task, an event or a time block, which is all that a drag changes.
  struct Span: Equatable {
    let id: UUID
    var start: Date
    var length: Int
    var end: Date { start.adding(minutes: length) }
  }
  var preview: Span?
  /// The unsaved new task while it is pressed. Its popover is closed then and opens again after a
  /// drag, so a task without a name is not lost.
  var draft: TaskDraft?
  /// The same for a new event.
  var event: EventDraft?
  /// What the new event was before, so that it can still turn back.
  @ObservationIgnored var switched: TaskDraft?
  @ObservationIgnored var switchedEvent: EventDraft?
  /// Stands for the new task in a preview.
  static let newTask = UUID()
  /// Stands for a project or group dragged in from outside.
  static let newBlock = UUID()
  /// What is being dragged in from outside the calendar.
  var planned: PlanDrag?
  /// The selected task was pressed while its popover was open. `ResizeArea` handles that press,
  /// so the gesture of the task must not.
  @ObservationIgnored var followed = false
  /// How far the days were scrolled when a task was pressed.
  @ObservationIgnored var pressedDays = 0.0

  /// Use the first valid time after a gap and the first occurrence of a repeated hour.
  static func time(_ minute: Int, on date: Date, calendar: Calendar) -> Date? {
    let carry = Int(floor(Double(minute) / 1440))
    let clock = minute - carry * 1440
    guard let day = calendar.date(byAdding: .day, value: carry, to: date) else { return nil }
    return calendar.date(
      bySettingHour: clock / 60, minute: clock % 60, second: 0, of: day,
      matchingPolicy: .nextTime, repeatedTimePolicy: .first)
  }

  /// Snap the moving edge on the clock, then measure elapsed minutes from the fixed edge.
  static func result(
    of span: Span, mode: Mode, days: Int, minutes: Double, calendar: Calendar
  ) -> Span? {
    let edge = mode == .bottom ? span.end : span.start
    let clock = calendar.component(.hour, from: edge) * 60 + calendar.component(.minute, from: edge)
    let snapped = Int(((Double(clock) + minutes) / 15).rounded()) * 15
    let minute = mode == .top ? max(0, snapped) : snapped
    guard let moved = time(minute + (mode == .move ? days * 1440 : 0), on: edge, calendar: calendar)
    else { return nil }
    switch mode {
    case .move:
      return Span(id: span.id, start: moved, length: span.length)
    case .bottom:
      let length = max(15, Int(moved.timeIntervalSince(span.start) / 60))
      return Span(id: span.id, start: span.start, length: length)
    case .top:
      let length = max(15, Int(span.end.timeIntervalSince(moved) / 60))
      return Span(id: span.id, start: span.end.adding(minutes: -length), length: length)
    }
  }
}

#if os(macOS)
  /// Lies over a task and lets clicks through. While the task is selected or new, it shows the resize pointer at the
  /// edges, and makes dragging work while the popover of the task is open.
  struct ResizeArea: NSViewRepresentable {
    let active: Bool
    let edge: CGFloat
    /// Whether the edges belong to the task, and not to midnight.
    let top: Bool
    let bottom: Bool
    /// What lies in front of it. A press there is not for this one.
    var covered: [CGRect] = []
    /// Called for every press on the selected task. Closes the open popover, or returns false
    /// when there is none.
    let dismiss: () -> Bool
    /// A drag that began while the popover was open: from, to, and whether it ended.
    let drag: (CGPoint, CGPoint, Bool) -> Void

    final class Area: NSView {
      var area: ResizeArea? {
        didSet { if area?.active != true { reset() } }
      }
      private var monitor: Any?
      private var pressed: CGPoint?
      private var resizing = false

      /// Views do not clip, so what is visible of them can be larger than they are.
      private func isHit(_ point: CGPoint) -> Bool {
        bounds.contains(point) && visibleRect.contains(point)
          && area?.covered.contains { $0.contains(point) } != true
      }

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
          matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
          if let self, event.window === self.window { follow(event) }
          return event
        }
      }
      /// SwiftUI ignores a press that closes a popover, so this follows the mouse from there.
      private func follow(_ event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if event.type == .leftMouseDown {
          pressed = nil
          if let area, area.active, isHit(location), area.dismiss() {
            pressed = location
          }
        } else if let pressed {
          let ended = event.type == .leftMouseUp
          if ended { self.pressed = nil }
          area?.drag(pressed, location, ended)
        }
      }
      func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pressed = nil
        reset()
      }

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // The popover is the key window while it is open, so the active app has to be enough.
        addTrackingArea(
          NSTrackingArea(
            rect: .zero,
            options: [
              .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp,
              .inVisibleRect,
            ], owner: self))
      }
      override func mouseEntered(with event: NSEvent) { point(event) }
      override func mouseMoved(with event: NSEvent) { point(event) }
      override func cursorUpdate(with event: NSEvent) { point(event) }
      override func mouseExited(with event: NSEvent) { reset() }

      private func point(_ event: NSEvent) {
        guard let area, area.active else { return }
        let location = convert(event.locationInWindow, from: nil)
        let y = location.y
        if !isHit(location) {
          reset()
        } else if area.top && y < area.edge {
          show(.top)
        } else if area.bottom && bounds.height - y < area.edge {
          show(.bottom)
        } else {
          reset()
        }
      }
      private func show(_ position: NSCursor.FrameResizePosition) {
        resizing = true
        NSCursor.frameResize(position: position, directions: .all).set()
      }
      private func reset() {
        if resizing { NSCursor.arrow.set() }
        resizing = false
      }
    }
    func makeNSView(context: Context) -> Area {
      let view = Area()
      view.area = self
      return view
    }
    func updateNSView(_ view: Area, context: Context) { view.area = self }
    static func dismantleNSView(_ view: Area, coordinator: ()) { view.stop() }
  }
#endif
