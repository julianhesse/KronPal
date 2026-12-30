import SwiftUI

#if os(macOS)
  /// Notices clicks elsewhere in the window, which most controls do not turn into a loss of focus.
  struct ClickAway: NSViewRepresentable {
    /// While a popover is open, a click only closes that.
    let paused: Bool
    let action: () -> Void
    /// Runs when the click that brought up this row turns out to be a double click.
    var doubleClick: (() -> Void)?
    final class Area: NSView {
      var action: () -> Void = {}
      var doubleClick: (() -> Void)?
      private var monitor: Any?
      private var began: TimeInterval = 0
      var paused = false {
        didSet { if oldValue, !paused { resumed = ProcessInfo.processInfo.systemUptime } }
      }
      private var resumed: TimeInterval = 0
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        began = ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
          [weak self] in self?.filter($0) ?? $0
        }
      }
      private func filter(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        if let doubleClick, event.clickCount == 2,
          event.timestamp - began < NSEvent.doubleClickInterval
        {
          // Rows may have moved since the first click, so it counts wherever it lands.
          if event.type == .leftMouseUp { Task { @MainActor in doubleClick() } }
          return nil
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
          // The end of a double click that opened this row must not press what appeared below it.
          let early = event.timestamp - began < NSEvent.doubleClickInterval
          return early && event.clickCount > 1 ? nil : event
        }
        // After the click has done its work, because closing moves the rows below.
        let closesPopover = paused || ProcessInfo.processInfo.systemUptime - resumed < 0.3
        if event.type == .leftMouseUp, !closesPopover { Task { @MainActor [action] in action() } }
        return event
      }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {
      view.action = action
      view.doubleClick = doubleClick
      view.paused = paused
    }
  }
#endif
