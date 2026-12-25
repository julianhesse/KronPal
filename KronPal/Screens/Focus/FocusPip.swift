import SwiftUI

/// What the bottom row of the picture in picture window has to say right now.
enum PipRow: Equatable {
  case away, leave, overtime, next
}

extension Store {
  // While paused, warn at the start of the departure minute, never after it.
  private func minutesUntil(_ date: Date) -> Int {
    if running { return Int(ceil(date.timeIntervalSince(now) / 60)) }
    return Int(date.timeIntervalSince(minute) / 60)
  }

  /// The event to leave for within 15 minutes. Nothing planned earlier may hide it.
  var eventSoon: Appointment? {
    let events = upcoming.compactMap { item -> Appointment? in
      // One that just started makes way for the next while the seconds count.
      guard case .event(let event) = item, !running || event.start > now else { return nil }
      return minutesUntil(leaveTime(event)) <= 15 ? event : nil
    }
    return events.min { leaveTime($0) < leaveTime($1) }
  }

  /// Leaving on time matters more than the plan, so it wins over overtime.
  var pipRow: PipRow {
    if awaySince != nil { return .away }
    if eventSoon != nil { return .leave }
    return current != nil && remaining < 0 ? .overtime : .next
  }

  /// "Leave in 44m" for an event with travel, nil without.
  func leaveText(_ event: Appointment) -> String? {
    let leave = leaveTime(event)
    guard leave < event.start else { return nil }
    let minutes = minutesUntil(leave)
    if minutes <= 0 { return "Leave now" }
    return minutes < 60 ? "Leave in \(minutes)m" : "Leave at " + focusClockTime(leave)
  }

  /// When the next item needs you, short enough for one row.
  func pipDetail(_ item: AgendaItem) -> String {
    // Leaving tonight for an event after midnight matters more than its date.
    if case .event(let event) = item, event.id == eventSoon?.id, let text = leaveText(event) {
      return text
    }
    guard calendar.isDate(item.start, inSameDayAs: today) else {
      return item.start.formatted(.dateTime.month(.abbreviated).day())
    }
    guard case .event(let event) = item else { return focusClockTime(item.start) }
    if let text = leaveText(event) { return text }
    let minutes = minutesUntil(event.start)
    if minutes <= 0 { return "Now" }
    return minutes < 60 ? "In \(minutes)m" : focusClockTime(event.start)
  }
}

#if os(macOS)
  /// Owns the floating window. It stays above other apps without taking the keyboard from them.
  @Observable final class FocusPip: NSObject, NSWindowDelegate {
    static let shared = FocusPip(autosaveName: "FocusPip")
    static let full = NSSize(width: 340, height: 166)
    /// Room for one more row, the subtask to work on.
    static let withSteps = NSSize(width: 340, height: 212)
    static let compact = NSSize(width: 164, height: 64)

    private(set) var isOpen = false
    private(set) var small = false
    private(set) var hasSteps = false
    var hovering = false
    private(set) var writing = false
    @ObservationIgnored private(set) var panel: NSPanel?
    @ObservationIgnored private var openMain: () -> Void = {}
    private let autosaveName: String?

    /// Without a name the window does not remember its place.
    init(autosaveName: String? = nil) { self.autosaveName = autosaveName }

    var size: NSSize { small ? Self.compact : large }
    private var large: NSSize { hasSteps ? Self.withSteps : Self.full }

    func toggle(_ store: Store, openMain: @escaping () -> Void) {
      if isOpen { close() } else { open(store, openMain: openMain) }
    }

    func open(_ store: Store, openMain: @escaping () -> Void) {
      self.openMain = openMain
      setHasSteps(store.steps != nil)
      if panel == nil { makePanel(store) }
      hovering = false
      isOpen = true
      panel?.orderFrontRegardless()
    }

    func close() {
      writing = false
      isOpen = false
      panel?.orderOut(nil)
    }

    func returnToApp(_ store: Store) {
      close()
      store.screen = .focus
      openMain()
      NSApp.activate(ignoringOtherApps: true)
    }

    func startWriting() {
      if small { setSmall(false) }
      writing = true
      panel?.makeKeyAndOrderFront(nil)
    }

    func stopWriting() {
      guard writing else { return }
      writing = false
      // Ordering out is what hands the keyboard back to the app the user came from.
      panel?.orderOut(nil)
      panel?.orderFrontRegardless()
    }

    func setSmall(_ value: Bool) {
      small = value
      fit()
    }

    func setHasSteps(_ value: Bool) {
      guard hasSteps != value else { return }
      hasSteps = value
      fit()
    }

    /// Resizes towards the nearest screen corner, so a window parked there stays there.
    private func fit() {
      guard let panel else { return }
      var frame = panel.frame
      if let area = panel.screen?.visibleFrame {
        if frame.midX > area.midX { frame.origin.x = frame.maxX - size.width }
        if frame.midY > area.midY { frame.origin.y = frame.maxY - size.height }
      }
      frame.size = size
      panel.setFrame(frame, display: true)
    }

    private func makePanel(_ store: Store) {
      let panel = PipPanel(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
      self.panel = panel
      panel.pip = self
      panel.title = "KronPal Picture in Picture"
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = true
      panel.minSize = Self.compact
      panel.maxSize = Self.withSteps
      let host = PipHostingView(
        rootView: PipView(pip: self).environment(store).preferredColorScheme(.dark))
      host.sizingOptions = []
      host.pip = self
      panel.contentView = host

      let restored = autosaveName.map { panel.setFrameUsingName($0) } ?? false
      let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame) }
      if restored && visible {
        setSmall(panel.frame.width < Self.threshold)
      } else if let area = NSScreen.main?.visibleFrame {
        panel.setFrame(
          NSRect(
            origin: NSPoint(x: area.maxX - size.width - 24, y: area.minY + 24),
            size: size), display: false)
      }
      if let autosaveName { panel.setFrameAutosaveName(autosaveName) }
      panel.delegate = self
    }

    private static let threshold = (full.width + compact.width) / 2

    /// There are two sizes. Dragging an edge snaps between them.
    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
      let target = size.width < Self.threshold && !writing
      if small != target { small = target }
      return self.size
    }
  }

  private final class PipPanel: NSPanel {
    weak var pip: FocusPip?
    // Only a note needs the keyboard. Buttons must not take it from the app underneath.
    override var canBecomeKey: Bool { pip?.writing == true }
    override var canBecomeMain: Bool { false }
  }

  private final class PipHostingView<Content: View>: NSHostingView<Content> {
    weak var pip: FocusPip?
    private var area: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // SwiftUI's onHover is not dependable while another app is active.
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let area { removeTrackingArea(area) }
      let new = NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
      addTrackingArea(new)
      area = new
    }
    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      if event.trackingArea === area { pip?.hovering = true }
    }
    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      if event.trackingArea === area { pip?.hovering = false }
    }
  }

  struct PipCommands: Commands {
    let store: Store
    var body: some Commands {
      CommandGroup(before: .windowArrangement) {
        PipMenuButton().environment(store).keyboardShortcut("p", modifiers: [.command, .option])
      }
    }
  }

  struct PipMenuButton: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    var body: some View {
      let pip = FocusPip.shared
      Button(pip.isOpen ? "Close Picture in Picture" : "Picture in Picture") {
        pip.toggle(store) { openWindow(id: "main") }
      }.disabled(store.current == nil && !pip.isOpen)
    }
  }
#endif
