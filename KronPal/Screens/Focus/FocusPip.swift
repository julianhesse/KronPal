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
    let cutoff = running ? max(minute, now) : minute
    var best: Appointment?
    var earliest = Date.distantFuture
    for event in data.events where event.kind == .event && !event.allDay && event.start > cutoff {
      let leave = leaveTime(event)
      // The agenda breaks equal departure times by start, then by calendar order.
      if minutesUntil(leave) <= 15,
        leave < earliest || leave == earliest && event.start < (best?.start ?? .distantFuture)
      {
        best = event
        earliest = leave
      }
    }
    return best
  }

  /// Leaving on time matters more than the plan, so it wins over overtime.
  var pipRow: PipRow {
    if awaySince != nil { return .away }
    return pipRow(leaving: eventSoon != nil)
  }
  func pipRow(leaving: Bool) -> PipRow {
    if leaving { return .leave }
    return current != nil && remaining < 0 ? .overtime : .next
  }

  /// "Leave in 44m" for an event with travel, nil without.
  func leaveText(_ event: Appointment) -> String? {
    let leave = leaveTime(event)
    guard leave < event.start else { return nil }
    let minutes = minutesUntil(leave)
    if minutes <= 0 { return "Leave now" }
    return minutes < 60 ? "Leave in \(minutes)m" : "Leave at " + KP.time(leave)
  }

  /// When the next item needs you, short enough for one row.
  func pipDetail(_ item: AgendaItem, leaving: Bool? = nil) -> String {
    // Leaving tonight for an event after midnight matters more than its date.
    if case .event(let event) = item, leaving ?? (event.id == eventSoon?.id),
      let text = leaveText(event)
    {
      return text
    }
    guard calendar.isDate(item.start, inSameDayAs: today) else {
      return item.start.formatted(.dateTime.month(.abbreviated).day())
    }
    guard case .event(let event) = item else { return KP.time(item.start) }
    if let text = leaveText(event) { return text }
    let minutes = minutesUntil(event.start)
    if minutes <= 0 { return "Now" }
    return minutes < 60 ? "In \(minutes)m" : KP.time(event.start)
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
    /// The size the user chose. An alarm always shows at full size.
    private var prefersSmall = false
    var small: Bool { prefersSmall && !alarming }
    private(set) var alarming = false
    private(set) var hasSteps = false
    var hovering = false
    private(set) var writing = false
    /// What is being written: a subtask, or a note.
    private(set) var writesStep = false
    /// Opened without being asked, so it also closes on its own.
    private(set) var automatic = false
    /// Opened by an alarm, although it would be closed otherwise.
    @ObservationIgnored private var forAlarm = false
    /// The task the user closed the window for. It stays closed until another one is in focus.
    @ObservationIgnored private var closedFor: UUID?
    /// Tests replace it, as they do not control which app is in front.
    @ObservationIgnored var appIsVisible: () -> Bool = {
      NSApp.isActive
        && NSApp.windows.contains {
          $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible && !$0.isMiniaturized
        }
    }
    @ObservationIgnored private(set) var panel: NSPanel?
    @ObservationIgnored var openMain: () -> Void = {}
    private let autosaveName: String?

    /// Without a name the window does not remember its place.
    init(autosaveName: String? = nil) { self.autosaveName = autosaveName }

    var size: NSSize { small ? Self.compact : large }
    private var large: NSSize { hasSteps && !alarming ? Self.withSteps : Self.full }

    func toggle(_ store: Store, openMain: @escaping () -> Void) {
      if isOpen { dismiss(store) } else { open(store, openMain: openMain) }
    }

    /// Closed by hand.
    func dismiss(_ store: Store) {
      closedFor = store.current?.id
      close()
      if store.alarm != nil { store.dismissAlarm() }
    }

    /// The user switched to another app.
    func leftApp(_ store: Store) {
      if store.alarm != nil {
        alarmRang(store)
      } else if store.data.autoPip, let current = store.current, current.id != closedFor {
        openAlone(store)
      }
    }
    func cameBack() { if automatic { close() } }
    func alarmRang(_ store: Store) {
      guard !isOpen, !appIsVisible() else { return }
      forAlarm = !store.data.autoPip || store.current?.id == closedFor
      openAlone(store)
    }
    private func openAlone(_ store: Store) {
      guard !isOpen else { return }
      show(store)
      automatic = true
    }

    func open(_ store: Store, openMain: @escaping () -> Void) {
      self.openMain = openMain
      closedFor = nil
      show(store)
    }
    private func show(_ store: Store) {
      setAlarming(store.alarm != nil)
      setHasSteps(store.steps != nil)
      if panel == nil { makePanel(store) }
      hovering = false
      isOpen = true
      panel?.orderFrontRegardless()
    }

    func close() {
      writing = false
      automatic = false
      forAlarm = false
      isOpen = false
      panel?.orderOut(nil)
    }

    func returnToApp(_ store: Store) {
      close()
      store.screen = .focus
      openMain()
      NSApp.activate(ignoringOtherApps: true)
    }

    func startWriting(step: Bool = false) {
      if small { setSmall(false) }
      writesStep = step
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
      prefersSmall = value
      fit()
    }

    func setAlarming(_ value: Bool) {
      guard alarming != value else { return }
      alarming = value
      fit()
      if !value, forAlarm { close() }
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
      if small != target, !alarming { prefersSmall = target }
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
