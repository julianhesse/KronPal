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

  /// The new time after dragging by whole days and minutes, on quarter hours.
  static func result(
    of span: Span, mode: Mode, days: Int, minutes: Double, calendar: Calendar
  ) -> Span? {
    let start = span.start
    let begin =
      calendar.component(.hour, from: start) * 60 + calendar.component(.minute, from: start)
    func snap(_ minute: Double) -> Int { Int((minute / 15).rounded()) * 15 }
    switch mode {
    case .move:
      let minute = snap(Double(begin) + minutes)
      // Minutes past midnight carry over to the neighboring day.
      let carry = Int(floor(Double(minute) / 1440))
      let clock = minute - carry * 1440
      guard
        let day = calendar.date(
          byAdding: .day, value: days + carry, to: calendar.startOfDay(for: start)),
        let moved = calendar.date(
          bySettingHour: clock / 60, minute: clock % 60, second: 0, of: day)
      else { return nil }
      return Span(id: span.id, start: moved, length: span.length)
    case .bottom:
      let end = snap(Double(begin + span.length) + minutes)
      return Span(id: span.id, start: start, length: max(15, end - begin))
    case .top:
      let end = begin + span.length
      let minute = min(max(0, snap(Double(begin) + minutes)), end - 15)
      guard
        let moved = calendar.date(
          bySettingHour: max(0, minute) / 60, minute: max(0, minute) % 60, second: 0, of: start)
      else { return nil }
      return Span(id: span.id, start: moved, length: end - max(0, minute))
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
