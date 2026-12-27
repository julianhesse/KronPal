#if os(macOS)
  import SwiftUI
  import XCTest

  @testable import KronPal

  /// Sends real mouse and scroll events to the Overview in a window of its own.
  @MainActor final class InteractionTests: XCTestCase {
    private final class KeyWindow: NSWindow {
      override var canBecomeKey: Bool { true }
      override var isKeyWindow: Bool { true }
    }
    private final class HostView<Content: View>: NSHostingView<Content> {
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    private var window: NSWindow!
    private var store: Store!

    /// Simulated scroll events have no position inside the window, so give them one.
    private static let placeScrollEvents: Void = {
      let selector = #selector(getter: NSEvent.locationInWindow)
      let method = class_getInstanceMethod(NSEvent.self, selector)!
      typealias Getter = @convention(c) (NSEvent, Selector) -> NSPoint
      let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
      let replacement: @convention(block) (NSEvent) -> NSPoint = {
        $0.type == .scrollWheel ? NSPoint(x: 500, y: 400) : original($0, selector)
      }
      method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()

    override func setUp() async throws {
      _ = Self.placeScrollEvents
      store = Store.demo()
      window = KeyWindow(
        contentRect: NSRect(x: 100, y: 0, width: 1208, height: 900),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = HostView(
        rootView: OverviewScreen().environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      window.makeKeyAndOrderFront(nil)
      await settle(0.8)
    }
    override func tearDown() async throws {
      window.close()
    }

    private func settle(_ seconds: Double = 0.3) async {
      try? await Task.sleep(for: .seconds(seconds))
    }
    private func acceptFirstClick(_ view: NSView?) {
      guard let view else { return }
      let accept: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
      class_replaceMethod(
        object_getClass(view), #selector(NSView.acceptsFirstMouse(for:)),
        imp_implementationWithBlock(accept), "B@:@")
    }
    /// Points from the top left, like the mockups.
    private func mouse(
      _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1
    ) {
      // The test app is not active, and scroll views ignore a first click in an inactive app.
      acceptFirstClick(window.contentView?.hitTest(NSPoint(x: x, y: 900 - y)))
      let event = NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: 900 - y), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
      NSApp.postEvent(event, atStart: false)
    }
    private func click(_ x: CGFloat, _ y: CGFloat) async {
      mouse(.leftMouseDown, x, y)
      await settle(0.05)
      mouse(.leftMouseUp, x, y)
      await settle()
    }
    private func wheel(_ dx: Double, _ dy: Double, _ phase: Int64, _ momentum: Int64 = 0) async {
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy),
        wheel2: Int32(dx), wheel3: 0)!
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
      event.setIntegerValueField(
        .mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
      event.setIntegerValueField(
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
        value: Int64(window.windowNumber))
      let screen = NSScreen.screens[0].frame.height
      event.location = CGPoint(
        x: window.frame.minX + 500, y: screen - (window.frame.maxY - 500))
      // Field 51 carries the window number that AppKit reads back into NSEvent.window.
      event.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(window.windowNumber))
      let converted = NSEvent(cgEvent: event)!
      NSApp.sendEvent(converted)
      await settle(0.012)
    }
    /// Finger phases, then the decaying momentum a trackpad adds to a flick.
    private func swipe(_ dx: Double, _ dy: Double = 0, steps: Int = 8, flick: Bool = true) async {
      await wheel(dx, dy, 1)
      for _ in 1..<steps { await wheel(dx, dy, 2) }
      if !flick { await settle(0.15) }
      await wheel(0, 0, 4)
      guard flick else { return }
      var scale = 1.0
      await wheel(dx, dy, 0, 1)
      while max(abs(dx), abs(dy)) * scale > 1 {
        scale *= 0.9
        await wheel(dx * scale, dy * scale, 0, 2)
      }
      await wheel(0, 0, 0, 3)
    }
    private func image(_ name: String) {
      for (i, w) in ([window!] + (window.childWindows ?? [])).enumerated() {
        guard let view = w.contentView?.superview ?? w.contentView,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { continue }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
          to: FileManager.default.temporaryDirectory.appending(path: "ui-\(name)-\(i).png"))
      }
    }

    private var popover: NSWindow? { window.childWindows?.first }
    /// Return, Escape, Tab, Shift-Tab and Backspace.
    private static let keyCodes: [Character: UInt16] = [
      "\r": 36, "\u{1b}": 53, "\t": 48, "\u{19}": 48, "\u{7f}": 51,
    ]
    private func type(_ text: String, pause: Double = 0.03) async {
      for character in text {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
          NSApp.postEvent(
            NSEvent.keyEvent(
              with: kind, location: .zero, modifierFlags: character == "\u{19}" ? .shift : [],
              timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: popover?.windowNumber ?? window.windowNumber, context: nil,
              characters: String(character), charactersIgnoringModifiers: String(character),
              isARepeat: false, keyCode: Self.keyCodes[character] ?? 0)!,
            atStart: false)
        }
        if pause > 0 { await settle(pause) }
      }
      await settle(pause > 0 ? 0.3 : 1)
    }

    func testClickTypeReturnCreatesTask() async throws {
      let count = store.data.tasks.count
      await click(600, 380)  // Friday, about 11:20
      image("create")
      XCTAssertNotNil(popover)
      XCTAssertEqual(store.data.tasks.count, count)
      await type("Call mum\r")
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, count + 1)
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Call mum")
      XCTAssertEqual(task.start, store.day(3).addingTimeInterval(11 * 3600))
      XCTAssertEqual(task.minutes, 60)
    }
    func testNewTaskPopoverSitsNextToTheTask() async throws {
      for y in [380.0, 660] {
        await click(600, y)
        let frame = try XCTUnwrap(popover).frame
        // The block runs from x 535 to 648 in the Friday column.
        XCTAssertEqual(frame.minX - window.frame.minX, 648, accuracy: 25)
        XCTAssertTrue((frame.minY...frame.maxY).contains(window.frame.maxY - y))
        XCTAssertEqual(frame.midY, window.frame.maxY - y, accuracy: 120)
        await type("\u{1b}")
      }
    }
    /// Uses the app's own window and menu, with the empty in-memory store tests run on.
    func testUndoShortcutsInTheAppMenu() async throws {
      let own = window!
      defer { window = own }
      window = try XCTUnwrap(NSApp.windows.first { $0.title == "KronPal" })
      window.setContentSize(NSSize(width: 1440, height: 900))
      await settle(1)
      func press(_ flags: CGEventFlags) async {
        // Z sits on a different key on QWERTY and QWERTZ keyboards.
        for code in [6, 16] as [CGKeyCode] {
          let raw = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
          raw.flags = flags
          let event = NSEvent(cgEvent: raw)!
          guard event.charactersIgnoringModifiers?.lowercased() == "z" else { continue }
          XCTAssertTrue(NSApp.mainMenu!.performKeyEquivalent(with: event))
        }
        await settle()
      }
      /// Menus refresh their titles when they open.
      func titles() async -> [String] {
        let menus = NSApp.mainMenu!.items.compactMap(\.submenu)
        for menu in menus { menu.delegate?.menuNeedsUpdate?(menu) }
        await settle()
        return menus.flatMap(\.items).map(\.title)
      }
      await click(832, 380)
      await type("Undo me\r")
      var names = await titles()
      XCTAssertTrue(names.contains("Undo New Task"))
      await press(.maskCommand)
      names = await titles()
      XCTAssertTrue(names.contains("Redo New Task"))
      await press([.maskCommand, .maskShift])
      names = await titles()
      XCTAssertTrue(names.contains("Undo New Task"))
      await press(.maskCommand)
    }
    func testDragSetsLength() async throws {
      mouse(.leftMouseDown, 600, 380)
      for y in stride(from: 390, through: 470, by: 10) {
        mouse(.leftMouseDragged, 600, CGFloat(y))
        await settle(0.02)
      }
      image("dragging")
      mouse(.leftMouseUp, 600, 470)
      await settle()
      await type("Long walk\r")
      XCTAssertEqual(store.data.tasks.last?.title, "Long walk")
      XCTAssertEqual(store.data.tasks.last?.minutes, 90)
    }
    private func pressCommandD() async {
      let window = popover ?? window!
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false,
        keyCode: 2)!
      XCTAssertTrue(window.performKeyEquivalent(with: event))
      await settle()
    }
    func testClickAwayAndEscapeWithoutATitleCreateNothing() async {
      let count = store.data.tasks.count
      await click(600, 380)
      await click(600, 600)
      image("away")
      XCTAssertNil(popover, "Clicking away closes and must not start another task")
      await click(600, 380)
      XCTAssertNotNil(popover)
      await type("\u{1b}")
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, count)
    }
    func testEscapeKeepsANewTaskAndCommandDDeletes() async throws {
      let count = store.data.tasks.count
      await click(600, 380)
      await type("Keep me\u{1b}")
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.last?.title, "Keep me")
      // It stays selected.
      await pressCommandD()
      XCTAssertEqual(store.data.tasks.count, count)
      store.undo()
      await settle()
      XCTAssertEqual(store.data.tasks.count, count + 1)
      await click(600, 380)
      XCTAssertNotNil(popover)
      await pressCommandD()
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, count)
      // A new one is dropped.
      await settle(0.4)
      await click(600, 380)
      await type("Never mind")
      await pressCommandD()
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, count)
    }
    func testCommandDLeavesATaskThatIsScrolledAway() async throws {
      let count = store.data.tasks.count
      await click(600, 250)
      await type("Early\u{1b}")
      XCTAssertEqual(store.data.tasks.last?.title, "Early")
      await swipe(0, -40, steps: 30, flick: false)
      await settle(0.5)
      image("scrolled-away")
      await pressCommandD()
      XCTAssertEqual(store.data.tasks.count, count + 1)
      await swipe(0, 40, steps: 10, flick: false)
      await settle(0.5)
      await pressCommandD()
      XCTAssertEqual(store.data.tasks.count, count)
    }
    func testEscapeKeepsATaskTypedInFocus() async throws {
      store.screen = .focus
      await show(FocusScreen())
      store.chooseFocus(in: FocusPlace(projectID: store.data.projects[0].id))
      await settle(0.6)
      XCTAssertNotNil(store.current)
      await click(250, 857)
      await type("During")
      // Escape reaches the Back button as a shortcut.
      let escape = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53)!
      XCTAssertTrue(window.performKeyEquivalent(with: escape))
      await settle(0.6)
      XCTAssertFalse(store.choosing)
      XCTAssertEqual(store.data.tasks.filter { $0.title == "During" }.count, 1)
      store.complete()
      await settle(0.6)
      XCTAssertNil(store.current)
      await click(250, 857)
      await type("Without\u{1b}")
      XCTAssertEqual(store.data.tasks.filter { $0.title == "Without" }.count, 1)
    }
    func testCommandDInTheOutline() async throws {
      let project = await openProject()
      await doubleClick(200, 233)
      await type("\rC\u{1b}")
      XCTAssertEqual(outline(project), ["A", "C", "B"])
      await pressCommandD()
      XCTAssertEqual(outline(project), ["A", "B"])
      await doubleClick(200, 233)
      await pressCommandD()
      XCTAssertEqual(outline(project), ["B"], "Also while typing")
      store.undo()
      XCTAssertEqual(outline(project), ["A", "B"])
    }
    func testBlockOpensPopoverAndSavesOnClickAway() async throws {
      let id = try XCTUnwrap(
        store.data.tasks.first { $0.title == "Practice problems, set 3" }?.id)
      await click(230, 530)
      image("edit")
      XCTAssertNotNil(popover)
      XCTAssertNil(window.attachedSheet)
      await type("New name")
      await click(600, 600)
      XCTAssertNil(popover)
      XCTAssertEqual(store.task(id)?.title, "New name")
    }
    func testCircleInTheCalendarCompletes() async throws {
      let id = try XCTUnwrap(
        store.data.tasks.first { $0.title == "Practice problems, set 3" }?.id)
      // Today 13:00 to 14:30.
      await click(191, 506)
      image("circle")
      XCTAssertEqual(store.task(id)?.done, true)
      XCTAssertNil(popover)
      await click(191, 506)
      XCTAssertEqual(store.task(id)?.done, false)
      await drag(CGPoint(x: 191, y: 506), CGPoint(x: 191, y: 570), name: "circle-drag")
      XCTAssertEqual(store.task(id)?.done, false, "Dragging by the circle moves the task")
      XCTAssertEqual(store.task(id)?.start, store.day(0).addingTimeInterval(14 * 3600))
      await click(230, 594)
      XCTAssertNotNil(popover, "The rest of the block still opens the task")
      XCTAssertEqual(store.task(id)?.done, false)
    }
    /// What the pointer carries, and where the pointer was when the drag began.
    private static var carried: (frame: NSRect, pointer: NSPoint)?
    private static let watchDrags: Void = {
      // SwiftUI begins drags with an event or, on newer systems, with a gesture.
      for (name, isEvent) in [("event", true), ("gesture", false)] {
        let selector = NSSelectorFromString("beginDraggingSessionWithItems:\(name):source:")
        guard let method = class_getInstanceMethod(NSView.self, selector) else { continue }
        typealias Begin = @convention(c) (
          NSView, Selector, [NSDraggingItem], NSObject, AnyObject
        ) -> NSDraggingSession
        let original = unsafeBitCast(method_getImplementation(method), to: Begin.self)
        let replacement:
          @convention(block) (NSView, [NSDraggingItem], NSObject, AnyObject) -> NSDraggingSession =
            { view, items, origin, source in
              let pointer =
                isEvent
                ? (origin as? NSEvent)?.locationInWindow
                : (origin as? NSGestureRecognizer)?.location(in: nil)
              if let item = items.first, let pointer, let picture = item.imageComponents?.first {
                let row = view.convert(item.draggingFrame, to: nil)
                carried = (picture.frame.offsetBy(dx: row.minX, dy: row.minY), pointer)
              }
              return original(view, selector, items, origin, source)
            }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
      }
    }()

    private func show(_ view: some View) async {
      window.contentView = HostView(
        rootView: view.environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      await settle(0.6)
    }
    func testPickingATaskInFocus() async throws {
      let project = store.data.projects[0]
      store.screen = .focus
      await show(FocusScreen())
      image("focus-timer")
      store.chooseFocus(in: FocusPlace(projectID: project.id))
      await settle(0.6)
      image("focus-pick")
      let first = try XCTUnwrap(store.current)
      await type(" ")
      XCTAssertTrue(store.running, "The space bar belongs to the timer only")
      XCTAssertEqual(store.current?.id, first.id)
      // The field at the bottom.
      await click(250, 857)
      await type("Read notes\r")
      let added = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(added.title, "Read notes")
      XCTAssertEqual(added.groupID, project.groups[0].id)
      XCTAssertEqual(store.current?.id, first.id)
      image("focus-added")
      await type("\r")
      XCTAssertEqual(store.current?.id, added.id, "Return without a title starts it")
      XCTAssertFalse(store.choosing)
      await type(" ")
      XCTAssertFalse(store.running)
      store.complete()
      await settle(0.6)
      image("focus-completed")
      window.setContentSize(NSSize(width: 848, height: 680))
      store.start(first)
      await settle(0.6)
      image("focus-small")
    }
    func testPickingATime() async throws {
      await click(1000, 340)
      XCTAssertNotNil(popover)
      image("time-closed")
      // Add time, below the title.
      let height = try XCTUnwrap(popover).frame.height
      try await clickPopover(80, 95)
      await settle(0.4)
      image("time-options")
      XCTAssertGreaterThan(try XCTUnwrap(popover).frame.height, height + 100)
      // Tomorrow opens and today closes.
      try await clickPopover(80, 274)
      await settle(0.4)
      image("time-tomorrow")
      try await clickPopover(80, 184)
      image("time-picked")
      await click(500, 860)
      let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Reply to landlord" })
      XCTAssertEqual(
        task.start, store.day(1).addingTimeInterval(Double(store.data.openMinute) * 60))
    }
    /// Points from the top left of the open popover.
    private func clickPopover(_ x: CGFloat, _ y: CGFloat) async throws {
      let popover = try XCTUnwrap(popover)
      let frame = popover.contentView?.superview ?? popover.contentView
      acceptFirstClick(frame?.hitTest(NSPoint(x: x, y: popover.frame.height - y)))
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(
          NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: popover.frame.height - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        await settle(0.05)
      }
      await settle()
    }

    func testSidePanelRowsCanBePickedUp() async throws {
      _ = Self.watchDrags
      let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Reply to landlord" })
      // Near the top and near the bottom of the row.
      for y in [CGFloat(325), 355] {
        Self.carried = nil
        PlanDrag.item = nil
        // The system does not track the pointer for an inactive app, so tell the view directly.
        window.contentView?.mouseMoved(
          with: NSEvent.mouseEvent(
            with: .mouseMoved, location: NSPoint(x: 1000, y: 900 - y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        await settle(0.1)
        mouse(.leftMouseDown, 1000, y)
        await settle(0.05)
        for x in stride(from: 995, through: 940, by: -5) {
          mouse(.leftMouseDragged, CGFloat(x), y)
          await settle(0.02)
        }
        mouse(.leftMouseUp, 940, y)
        await settle(0.6)
        XCTAssertEqual(PlanDrag.item, .task(task.id))
        let carried = try XCTUnwrap(Self.carried)
        XCTAssertEqual(
          carried.frame.maxY - carried.pointer.y, 38, accuracy: 4, "Stays above the pointer")
      }
      PlanDrag.item = nil
    }
    func testTimeBlockOpensMovesAndResizes() async throws {
      let project = store.data.projects[2]
      // Friday, 11:00 to 13:00, with a task inside.
      let start = store.day(3).addingTimeInterval(11 * 3600)
      let id = store.reserve(project.id, start: start).id
      store.updateBlock(id) { $0.duration = 120 }
      let task = store.addTask("Inside", estimate: 30, start: start.addingTimeInterval(3600))
      await settle()
      image("block")
      await click(600, 385)
      image("block-open")
      XCTAssertNotNil(popover)
      XCTAssertEqual(store.data.tasks.last?.id, task.id, "Clicking it creates no task")
      await click(800, 700)
      XCTAssertNil(popover)
      await drag(CGPoint(x: 600, y: 385), CGPoint(x: 600, y: 449), name: "block-drag")
      XCTAssertEqual(store.block(id)?.start, start.addingTimeInterval(3600))
      XCTAssertEqual(store.block(id)?.duration, 120)
      store.undo()
      await settle()
      XCTAssertEqual(store.block(id)?.start, start)
      await click(600, 435)
      XCTAssertNotNil(popover, "The task inside is on top")
      await type("\u{1b}")
      XCTAssertEqual(store.data.blocks.count, 1)
      store.revealed = id
      await settle(0.9)
      XCTAssertNotNil(popover)
      XCTAssertNil(store.revealed)
    }
    func testEventAndSidePanelOpenPopovers() async {
      await click(230, 390)
      image("event")
      XCTAssertNotNil(popover)
      await click(600, 600)
      XCTAssertNil(popover)
      await click(1000, 340)
      image("panel")
      XCTAssertNotNil(popover)
    }
    /// The day of the fifth column, found by creating a task there.
    private func fifthColumn() async throws -> Date {
      await click(600, 380)
      await type("Probe\r")
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Probe")
      store.delete(task)
      return store.calendar.startOfDay(for: try XCTUnwrap(task.start))
    }
    func testSlowSwipesFollowTheFingers() async throws {
      // 119 points per day. 15 steps of 24 points are three days, back and forth.
      await swipe(-24, steps: 15, flick: false)
      await settle(0.6)
      image("sideways")
      var day = try await fifthColumn()
      XCTAssertEqual(day, store.day(6))
      await swipe(24, steps: 15, flick: false)
      await settle(0.6)
      day = try await fifthColumn()
      XCTAssertEqual(day, store.day(3))
    }
    func testFlicksStopOnTheirOwn() async throws {
      let strip = try XCTUnwrap(strip(in: window.contentView!))
      for speed in [-30.0, 30, -60, 60] {
        let before = strip.days
        await swipe(speed)
        await landed(strip)
        let landed = strip.days
        XCTAssertEqual(landed, landed.rounded(), "Must end on a whole day")
        await settle(0.3)
        XCTAssertEqual(strip.days, landed, "Must stand still after a flick")
        let moved = landed - before
        XCTAssertTrue((speed < 0 ? 1...21 : -21...(-1)).contains(moved), "\(speed): \(moved)")
      }
    }
    /// Waits for a glide to end, three seconds at most.
    private func landed(_ strip: StripScroll) async {
      for _ in 0..<60 where strip.target != nil { await settle(0.05) }
    }
    private func strip(in view: NSView) -> StripScroll? {
      if let catcher = view as? ScrollCatcher.Catcher { return catcher.strip }
      return view.subviews.lazy.compactMap { self.strip(in: $0) }.first
    }
    /// The glide only runs in a visible window, so this one comes to the front briefly.
    func testGlideIsSmoothAndEndsOnAWholeDay() async throws {
      window.level = .floating
      window.orderFrontRegardless()
      await settle(0.5)
      try XCTSkipUnless(window.occlusionState.contains(.visible), "Needs an unlocked screen")
      let strip = try XCTUnwrap(strip(in: window.contentView!))
      for (width, speeds) in [(1059.0, [-30.0]), (1133, [30]), (1208, [-30, 30])] {
        window.setContentSize(NSSize(width: width, height: 900))
        await settle(0.4)
        for speed in speeds {
          let start = strip.days
          await wheel(speed, 0, 1)
          for _ in 0..<8 { await wheel(speed, 0, 2) }
          await wheel(0, 0, 4)
          var last = 0.0
          for _ in 0..<15 {
            let moved = (strip.days - start) * (speed < 0 ? 1 : -1)
            XCTAssertGreaterThanOrEqual(moved, last - 1e-6, "Never turns around")
            last = moved
            await settle(0.08)
          }
          await landed(strip)
          let end = strip.days
          XCTAssertEqual(end, end.rounded())
          XCTAssertTrue((1...21).contains(last))
          await settle(0.2)
          XCTAssertEqual(strip.days, end)
        }
      }
    }
    func testVerticalScrollStillWorks() async throws {
      await swipe(0, -20, steps: 15, flick: false)
      await settle(1)
      await click(600, 380)
      await type("Evening\r")
      let start = try XCTUnwrap(store.data.tasks.last?.start)
      XCTAssertEqual(store.calendar.startOfDay(for: start), store.day(3))
      XCTAssertGreaterThan(start, store.day(3).addingTimeInterval(13 * 3600))
    }

    private func drag(_ from: CGPoint, _ to: CGPoint, name: String) async {
      mouse(.leftMouseDown, from.x, from.y)
      for i in 1...10 {
        let t = CGFloat(i) / 10
        mouse(.leftMouseDragged, from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t)
        await settle(0.02)
      }
      image(name)
      mouse(.leftMouseUp, to.x, to.y)
      await settle()
    }
    func testDraggingAndStretchingTasks() async throws {
      let id = try XCTUnwrap(
        store.data.tasks.first { $0.title == "Practice problems, set 3" }?.id)
      func time(_ hours: Double, _ day: Int) -> Date {
        store.day(day).addingTimeInterval(hours * 3600)
      }
      // Today 13:00 to 14:30. Three days right, one hour up.
      await drag(CGPoint(x: 230, y: 530), CGPoint(x: 587, y: 466), name: "move")
      XCTAssertNil(popover, "A drag is not a click")
      XCTAssertEqual(store.task(id)?.start, time(12, 3))
      XCTAssertEqual(store.task(id)?.minutes, 90)
      // An unselected task moves even when it is grabbed at its edge.
      await drag(CGPoint(x: 587, y: 521), CGPoint(x: 587, y: 585), name: "move-edge")
      XCTAssertEqual(store.task(id)?.start, time(13, 3))
      XCTAssertEqual(store.task(id)?.minutes, 90)
      await drag(CGPoint(x: 587, y: 495), CGPoint(x: 587, y: 431), name: "move-edge-top")
      XCTAssertEqual(store.task(id)?.start, time(12, 3))
      XCTAssertEqual(store.task(id)?.minutes, 90)
      // A click selects it. Its popover is still open when the resizing starts.
      await click(587, 470)
      XCTAssertNotNil(popover)
      // Pull the bottom edge from 13:30 to 15:00. 12:00 is at y 428, one hour is 64 points.
      await drag(CGPoint(x: 587, y: 521), CGPoint(x: 587, y: 617), name: "stretch")
      XCTAssertEqual(store.task(id)?.start, time(12, 3))
      XCTAssertEqual(store.task(id)?.minutes, 180)
      // Pull the top edge down to 13:00.
      await drag(CGPoint(x: 587, y: 431), CGPoint(x: 587, y: 495), name: "stretch-top")
      XCTAssertEqual(store.task(id)?.start, time(13, 3))
      XCTAssertEqual(store.task(id)?.minutes, 120)
      await click(587, 560)
      XCTAssertNotNil(popover, "A click still opens the popover")
      // The whole task can be dragged while its popover is open, too. One day left and back.
      await drag(CGPoint(x: 587, y: 560), CGPoint(x: 468, y: 560), name: "move-open")
      XCTAssertNil(popover)
      XCTAssertEqual(store.task(id)?.start, time(13, 2))
      XCTAssertEqual(store.task(id)?.minutes, 120)
      await drag(CGPoint(x: 468, y: 560), CGPoint(x: 587, y: 560), name: "move-back")
      // Clicking an empty spot deselects, so the edge moves the task again.
      await click(587, 700)
      await type("\u{1b}")
      XCTAssertNil(popover)
      await drag(CGPoint(x: 587, y: 617), CGPoint(x: 587, y: 681), name: "deselected")
      XCTAssertEqual(store.task(id)?.start, time(14, 3))
      XCTAssertEqual(store.task(id)?.minutes, 120)
    }
    func testStretchingANewTask() async throws {
      let count = store.data.tasks.count
      func time(_ hours: Double, _ day: Int) -> Date {
        store.day(day).addingTimeInterval(hours * 3600)
      }
      // Friday 11:00 to 12:00. 12:00 is at y 428, one hour is 64 points.
      await click(600, 380)
      // Without a name yet: pull the bottom edge to 13:00, then the top edge to 10:00.
      await drag(CGPoint(x: 600, y: 424), CGPoint(x: 600, y: 488), name: "new-stretch")
      XCTAssertNotNil(popover, "Goes on editing")
      XCTAssertEqual(store.data.tasks.count, count)
      await type("Walk")
      await drag(CGPoint(x: 600, y: 367), CGPoint(x: 600, y: 303), name: "new-stretch-top")
      image("new-stretched")
      XCTAssertNotNil(popover)
      XCTAssertEqual(store.data.tasks.count, count, "Not saved by dragging")
      // A quick drag of the whole task, one day to the left.
      mouse(.leftMouseDown, 600, 390)
      mouse(.leftMouseDragged, 540, 390)
      mouse(.leftMouseDragged, 481, 390)
      mouse(.leftMouseUp, 481, 390)
      await settle(0.8)
      image("new-moved")
      XCTAssertNotNil(popover)
      await type("\r")
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, count + 1)
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Walk")
      XCTAssertEqual(task.start, time(10, 2))
      XCTAssertEqual(task.minutes, 180)
      XCTAssertEqual(task.estimate, 180)
      // It stays selected, so its edge still resizes it.
      XCTAssertNotNil(resizeArea(in: try XCTUnwrap(window.contentView)))
      // Quickly stretched in place, the popover opens again with the new time.
      await click(600, 700)
      await type("Tea")
      let start = CGPoint(x: 600, y: 744)
      mouse(.leftMouseDown, start.x, start.y)
      mouse(.leftMouseDragged, start.x, start.y + 20)
      mouse(.leftMouseDragged, start.x, start.y + 32)
      mouse(.leftMouseUp, start.x, start.y + 32)
      await settle(0.8)
      XCTAssertNotNil(popover)
      await type("!\r")
      XCTAssertEqual(store.data.tasks.last?.minutes, 90)
      // Clicking a new task finishes it.
      await click(719, 700)
      await type("Read")
      await click(719, 700)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.last?.title, "Read")
      XCTAssertEqual(store.data.tasks.count, count + 3)
    }
    private func resizeArea(in view: NSView) -> ResizeArea.Area? {
      if let view = view as? ResizeArea.Area, view.area?.active == true { return view }
      return view.subviews.lazy.compactMap { self.resizeArea(in: $0) }.first
    }
    func testResizePointerOnlyOnSelectedTask() async throws {
      // The system does not track the pointer for an inactive app, so tell the view directly.
      func cursor(_ area: ResizeArea.Area, _ y: CGFloat) -> NSCursor {
        area.mouseMoved(
          with: NSEvent.mouseEvent(
            with: .mouseMoved, location: NSPoint(x: 230, y: 900 - y), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 0, pressure: 0)!)
        return NSCursor.current
      }
      let content = try XCTUnwrap(window.contentView)
      XCTAssertNil(resizeArea(in: content))
      // Today 13:00 to 14:30.
      await click(230, 530)
      XCTAssertNotNil(popover)
      let area = try XCTUnwrap(resizeArea(in: content))
      XCTAssertEqual(area.convert(area.bounds, to: nil).height, 94, accuracy: 1)
      NSCursor.arrow.set()
      XCTAssertEqual(cursor(area, 530), .arrow)
      XCTAssertNotEqual(cursor(area, 584), .arrow)
      XCTAssertEqual(cursor(area, 530), .arrow)
      XCTAssertNotEqual(cursor(area, 495), .arrow)
      await click(230, 530)
      XCTAssertNil(popover, "Clicking the task again closes its popover")
      XCTAssertNotNil(resizeArea(in: content), "It stays selected")
      await click(600, 700)
      await type("\u{1b}")
      XCTAssertNil(resizeArea(in: content), "Neither the task nor the canceled new one")
      XCTAssertEqual(NSCursor.current, .arrow, "Deselecting takes the pointer back")
    }
    /// Shows a project with the tasks A and B in place of the calendar.
    private func openProject() async -> UUID {
      store = Store(service: FakeCalendarService())
      let project = Project(name: "P", color: .blue)
      store.data.projects = [project]
      for title in ["A", "B"] { store.addTask(title, projectID: project.id) }
      window.contentView = HostView(
        rootView: ProjectScreen(projectID: project.id).environment(store)
          .preferredColorScheme(.dark).foregroundStyle(.white).background(.black))
      await settle(0.8)
      return project.id
    }
    func testNewTaskRepeats() async throws {
      _ = await openProject()
      await doubleClick(200, 270)
      await type("\r")
      await type("C")
      image("repeat-new")
      // The third button, after the time and the deadline.
      await click(328, 331)
      image("repeat-new-open")
      XCTAssertNotNil(popover)
      await click(400, 700)
      XCTAssertNil(popover)
      await type("lean")
      image("repeat-new-set")
      await click(400, 700)
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Clean")
      XCTAssertEqual(store.habit(task)?.rhythm, .after(1, .week))
    }
    func testHabitsInTheOutline() async throws {
      let id = await openProject()
      let group = store.data.projects[0].groups[0].id
      let today = Day(store.today, in: store.calendar)
      func add(_ title: String, _ rhythm: Rhythm, _ ago: [Int]) -> WorkItem {
        let task = store.addTask(title, projectID: id, groupID: group)
        store.data.habits.append(Habit(taskID: task.id, rhythm: rhythm, since: today + -90))
        store.data.habitLog += ago.map { HabitEntry(taskID: task.id, day: today + -$0) }
        return task
      }
      let clean = add("Clean the kitchen", .after(1, .week), [44, 37, 30, 21, 14, 7, 2])
      _ = add("Water the plants", .after(10, .day), [16, 6])
      let vacuum = add("Vacuum", .after(1, .week), [30, 20, 10])
      _ = add("Checkup", .after(1, .year), [40])
      _ = add("Run", .on([today.weekday, (today + 3).weekday]), [14, 11, 7])
      await settle(0.6)
      image("habits")
      // The third habit, which is late.
      let row = 413.0
      await click(90, row)
      XCTAssertEqual(store.habitDays(vacuum.id).last, today)
      XCTAssertEqual(store.task(vacuum.id)?.done, false)
      image("habits-checked")
      await click(90, row)
      XCTAssertEqual(store.habitDays(vacuum.id).last, today + -10)
      await click(300, row)
      image("habits-selected")

      let editor = TaskEditor()
      await show(
        Color.black.frame(width: 300, height: 100).taskPopover(.row(clean.id), edge: .bottom)
          .environment(editor))
      editor.open(TaskDraft(clean, store: store), at: .row(clean.id), in: store)
      await settle(0.8)
      image("habit-popover")
      editor.draft?.rhythm = nil
      editor.close(in: store)
      await settle(0.5)
      var draft = TaskDraft(clean, store: store)
      draft.rhythm = .on([1, 4])
      editor.open(draft, at: .row(clean.id), in: store)
      await settle(0.8)
      image("habit-weekdays")
      editor.close(in: store)
      XCTAssertEqual(store.data.habits.first { $0.taskID == clean.id }?.rhythm, .on([1, 4]))
      await settle(0.5)
      await show(TodayPanel().environment(editor).frame(width: 330, height: 880))
      image("habits-today")
    }
    /// The outline as text, with a dash per level.
    private func outline(_ project: UUID) -> [String] {
      func walk(_ items: [WorkItem], _ depth: Int) -> [String] {
        items.flatMap {
          [String(repeating: "-", count: depth) + $0.title]
            + walk(store.children($0.id), depth + 1)
        }
      }
      return walk(store.data.tasks.filter { $0.projectID == project && $0.parentID == nil }, 0)
    }
    private func doubleClick(_ x: CGFloat, _ y: CGFloat) async {
      for count in [1, 2] {
        mouse(.leftMouseDown, x, y, clicks: count)
        await settle(0.03)
        mouse(.leftMouseUp, x, y, clicks: count)
        await settle(0.03)
      }
      await settle()
    }
    func testTypingSeveralTasksInTheOutline() async throws {
      let project = await openProject()
      image("outline")
      await doubleClick(200, 233)
      image("outline-edit")
      XCTAssertNil(popover, "Editing happens in the row")
      await type("1\rC\t2\rD\r")
      image("outline-typing")
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "-", "B"])
      await type("E\u{19}3\r\r")
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "E3", "B"])
      XCTAssertNil(store.draftID)
      // Escape drops an empty row, Backspace in one goes back up.
      await type("\r\u{1b}")
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "E3", "B"])
      await type("\r\r\u{7f}4\r\r")
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "E34", "B"])
      while store.canUndo { store.undo() }
      XCTAssertEqual(outline(project), ["A", "B"])
    }
    func testTypingFasterThanRowsAppear() async throws {
      let project = await openProject()
      await doubleClick(200, 233)
      await type("1\rC\t2\rD\r", pause: 0)
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "-", "B"])
      await type("E\u{19}3\r\r", pause: 0)
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "E3", "B"])
      await type("\r\r\u{7f}4\r\r", pause: 0)
      XCTAssertEqual(outline(project), ["A1", "-C2", "-D", "E34", "B"])
    }
    func testActionButtonsWhileTyping() async throws {
      let project = await openProject()
      func task(_ title: String) -> WorkItem? { store.data.tasks.first { $0.title == title } }
      await doubleClick(200, 233)
      // Plan a time, then go on typing in the same title.
      await click(156, 257)
      image("outline-time")
      XCTAssertNil(task("A")?.start)
      // Other time, the last entry. How many there are depends on the time of day.
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 39)
      image("outline-time-picked")
      await click(400, 700)
      XCTAssertNil(popover)
      XCTAssertNotNil(task("A")?.start)
      await type("1")
      // Closing the row above moves this one up under the second click.
      await doubleClick(200, 302)
      XCTAssertNil(popover, "The second click must not press a button")
      await type("2\r")
      XCTAssertEqual(outline(project), ["A1", "B2", ""])
      // A time set on a new task belongs to its creation.
      await type("C")
      image("outline-new")
      await click(156, 341)
      image("outline-new-time")
      // Other time, the last entry. How many there are depends on the time of day.
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 39)
      await click(400, 700)
      await type("3")
      await click(400, 700)
      XCTAssertNotNil(task("C3")?.start)
      XCTAssertEqual(store.undoTitle, "Undo New Task")
      // The info button opens the whole card.
      await doubleClick(200, 235)
      image("outline-planned")
      await click(835, 228)
      image("outline-details")
      XCTAssertNotNil(popover)
      XCTAssertEqual(outline(project), ["A1", "B2", "C3"])
    }
    func testActionButtonsOnASelectedTask() async throws {
      let project = await openProject()
      func task(_ title: String) -> WorkItem? { store.data.tasks.first { $0.title == title } }
      await click(200, 233)
      image("outline-selected")
      await settle(0.4)
      await click(156, 257)
      image("outline-selected-time")
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 39)
      await click(400, 700)
      XCTAssertNil(popover)
      XCTAssertNotNil(task("A")?.start)
      image("outline-selected-planned")
      XCTAssertEqual(outline(project), ["A", "B"], "Nothing was typed")
      // The first click closes A and moves B up. The second one still belongs to B.
      await settle(0.4)
      await doubleClick(200, 302)
      await type("2")
      await click(400, 700)
      XCTAssertEqual(outline(project), ["A", "B2"])
      image("outline-deselected")
    }
    func testNotesAndTagsInTheOutline() async throws {
      _ = await openProject()
      store.setTag("errands", on: store.data.tasks[1], true)
      await click(200, 233)
      await settle(0.4)
      image("details-selected")
      await click(562, 257)
      XCTAssertNotNil(popover)
      image("details-popover")
      // The field for tags comes first.
      try await clickPopover(60, 66)
      await type("home,er\r")
      image("details-tags")
      await click(400, 700)
      XCTAssertNil(self.popover)
      XCTAssertEqual(store.data.tasks[0].tags, ["er", "home"])
      image("details-row")
    }
    func testSearchScreen() async throws {
      store = Store.demo()
      window.contentView = HostView(
        rootView: SearchScreen().environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      await settle(0.8)
      image("search-empty")
      await type("set")
      XCTAssertEqual(store.search.text, "set")
      image("search-text")
      store.search = TaskSearch(tag: "waiting for")
      await settle(0.4)
      image("search-tag")
      await click(300, 270)
      image("search-popover")
      XCTAssertNotNil(popover)
      await type("\u{1b}")
    }
    func testUnsavedDetailsSurviveQuittingAndUndo() async throws {
      _ = await openProject()
      await click(200, 233)
      await click(562, 257)
      try await clickPopover(60, 118)
      await type("Typed")
      image("details-typed")
      XCTAssertEqual(store.data.tasks[0].notes, "")
      store.quit()
      XCTAssertEqual(store.data.tasks[0].notes, "Typed")
      // Notes in Focus, then undo of the step that made the task.
      store = Store(service: FakeCalendarService())
      let task = store.undoable("New Task") { store.addTask("A") }
      store.start(task)
      window.contentView = HostView(
        rootView: FocusScreen().environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      await settle(0.8)
      image("focus-empty")
      await click(900, 132)
      await type("Thought")
      image("focus-typed")
      XCTAssertEqual(store.task(task.id)?.notes, "")
      store.undo()
      XCTAssertNotNil(store.task(task.id))
      store.redo()
      XCTAssertEqual(store.task(task.id)?.notes, "Thought")
    }
    func testFocusNotes() async throws {
      window.contentView = HostView(
        rootView: FocusScreen().environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      await settle(0.8)
      image("focus-notes")
    }
    func testClickingAwayFinishesTyping() async throws {
      let project = await openProject()
      await doubleClick(200, 233)
      await type("1\rC")
      await click(400, 700)
      XCTAssertNil(store.draftID)
      XCTAssertEqual(outline(project), ["A1", "C", "B"])
      image("outline-away")
    }
    func testCalendarEventsCannotBeDragged() async {
      let before = store.data.events.map(\.start)
      await drag(CGPoint(x: 230, y: 390), CGPoint(x: 587, y: 600), name: "event-drag")
      XCTAssertEqual(store.data.events.map(\.start), before)
    }
  }
#endif
