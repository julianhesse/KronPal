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
    private func scroll(
      _ dx: Double, _ dy: Double, _ phase: Int64 = 0, _ momentum: Int64 = 0
    ) -> NSEvent {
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
      return NSEvent(cgEvent: event)!
    }
    private func wheel(_ dx: Double, _ dy: Double, _ phase: Int64, _ momentum: Int64 = 0) async {
      NSApp.sendEvent(scroll(dx, dy, phase, momentum))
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
    /// Return, Shift-Return, Escape, Tab, Shift-Tab and Backspace.
    private static let keyCodes: [Character: UInt16] = [
      "\r": 36, "\u{0b}": 36, "\u{1b}": 53, "\t": 48, "\u{19}": 48, "\u{7f}": 51,
    ]
    private func type(_ text: String, pause: Double = 0.03) async {
      for key in text {
        let character = key == "\u{0b}" ? "\r" : key
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
          NSApp.postEvent(
            NSEvent.keyEvent(
              with: kind, location: .zero, modifierFlags: ["\u{19}", "\u{0b}"].contains(key) ? .shift : [],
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

    /// Shows the demo with its own calendar, as the other one has no events that can be edited.
    private func showCalendar() async {
      store = Store.demoWithCalendar()
      await store.refreshConnection()
      window.contentView = HostView(
        rootView: OverviewScreen().environment(store).preferredColorScheme(.dark)
          .foregroundStyle(.white).background(.black))
      await settle(0.8)
    }
    func testSwitchingToAnEventGoesOnTyping() async throws {
      await showCalendar()
      await click(590, 604)
      await type("Lunch")
      try await clickPopover(115, 40)
      image("event-new")
      await type(" with Mia")
      try await clickPopover(60, 40)
      await type(" and")
      try await clickPopover(115, 40)
      await type(" Tom\r")
      XCTAssertNil(popover)
      let titles = store.data.events.filter { $0.start > store.day(3) }.map(\.title)
      XCTAssertTrue(titles.contains("Lunch with Mia and Tom"), "\(Set(titles))")
    }
    func testEventPopoverGrowsWithItsTitle() async throws {
      await showCalendar()
      await click(235, 746)
      let height = try XCTUnwrap(popover).frame.height
      await type("Something with a quite long title that needs two lines")
      image("event-long")
      let popover = try XCTUnwrap(popover)
      XCTAssertGreaterThan(popover.frame.height, height + 10)
      XCTAssertEqual(
        popover.frame.height, try XCTUnwrap(popover.contentView).fittingSize.height, accuracy: 2)
      await store.refreshConnection()
      await settle()
      XCTAssertNotNil(self.popover, "A sync must not interrupt typing")
      await type("\r")
      await store.refreshConnection()
      let saved = store.data.events.filter { $0.title.hasPrefix("Something with") }
      XCTAssertEqual(saved.map(\.start), [store.day(0).addingTimeInterval(16 * 3600)])
      XCTAssertFalse(store.data.events.contains { $0.title == "Call with Emily" })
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
      try await comeToFront()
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
    func testStartFocusUsesTheTypedTitleOnce() async {
      store.screen = .focus
      store.chooseFocus(in: FocusPlace(projectID: store.data.projects[0].id))
      await show(FocusScreen())
      await click(250, 857)
      await type("Write outline")
      await click(620, 857)
      XCTAssertEqual(store.current?.title, "Write outline")
      XCTAssertEqual(store.data.tasks.filter { $0.title == "Write outline" }.count, 1)
    }
    func testFinishingFocusEditsKeepsTheOriginalParentAndNote() async throws {
      let parent = try XCTUnwrap(store.current)
      await show(BreakDown(task: parent).frame(width: 320).frame(width: 1208, height: 900))
      await click(550, 450)
      await type("Check draft")
      store.start(store.addTask("Other"))
      store.finishEditing()
      store.finishEditing()
      XCTAssertEqual(store.children(parent.id).filter { $0.title == "Check draft" }.count, 1)
      store.addNote("Before")
      let note = try XCTUnwrap(store.data.notes.last)
      await show(NoteRow(note: note).frame(width: 320).frame(width: 1208, height: 900))
      await doubleClick(500, 450)
      await type("After")
      store.finishEditing()
      XCTAssertTrue(store.data.notes.last?.text.contains("After") == true)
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
      await pressCommandD()
      XCTAssertEqual(outline(project), [], "The next task was selected")
      store.undo()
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
      try await clickPopover(80, 159)
      await settle(0.4)
      image("time-options")
      XCTAssertGreaterThan(try XCTUnwrap(popover).frame.height, height + 100)
      // Tomorrow opens and today closes.
      try await clickPopover(80, 338)
      await settle(0.4)
      image("time-tomorrow")
      try await clickPopover(80, 248)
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
        // SwiftUI ignores a pointer that moves without having entered.
        let pointer = NSEvent.mouseEvent(
          with: .mouseMoved, location: NSPoint(x: 1000, y: 900 - y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        window.contentView?.mouseEntered(with: pointer)
        window.contentView?.mouseMoved(with: pointer)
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
    func testResizingATimeBlockRightAfterSelectingIt() async throws {
      let project = store.data.projects[2]
      // Friday, 11:00 to 13:00. 11:00 is at y 364, one hour is 64 points.
      let start = store.day(3).addingTimeInterval(11 * 3600)
      let id = store.reserve(project.id, start: start).id
      store.updateBlock(id) { $0.duration = 120 }
      await settle()
      await click(600, 440)
      XCTAssertNotNil(popover)
      await drag(CGPoint(x: 600, y: 488), CGPoint(x: 600, y: 552), name: "block-stretch")
      XCTAssertEqual(store.block(id)?.start, start)
      XCTAssertEqual(store.block(id)?.duration, 180, "bottom, popover open")
      await drag(CGPoint(x: 600, y: 367), CGPoint(x: 600, y: 303), name: "block-stretch-top")
      XCTAssertEqual(store.block(id)?.start, start.addingTimeInterval(-3600))
      XCTAssertEqual(store.block(id)?.duration, 240, "top, popover closed")
      await click(600, 440)
      XCTAssertNotNil(popover)
      await drag(CGPoint(x: 600, y: 303), CGPoint(x: 600, y: 367), name: "block-shrink-top")
      XCTAssertEqual(store.block(id)?.start, start)
      XCTAssertEqual(store.block(id)?.duration, 180, "top, popover open")
    }
    func testPressesNextToAnOpenTimeBlockLeaveItAlone() async throws {
      let project = store.data.projects[2]
      let start = store.day(3).addingTimeInterval(11 * 3600)
      let id = store.reserve(project.id, start: start, length: 120).id
      let task = store.addTask("Inside", estimate: 60, start: start.addingTimeInterval(3600))
      await settle()
      let block = try XCTUnwrap(store.block(id))
      // On the task in front, right at the edge that both share, and far away on an empty day.
      for from in [CGPoint(x: 600, y: 488), CGPoint(x: 719, y: 700)] {
        await click(600, 385)
        XCTAssertNotNil(popover)
        await drag(from, CGPoint(x: from.x, y: from.y + 64), name: "block-beside")
        XCTAssertNil(popover)
        XCTAssertEqual(store.block(id), block)
        XCTAssertEqual(store.task(task.id)?.start, task.start)
        XCTAssertEqual(store.task(task.id)?.minutes, 60)
        await settle(0.4)
      }
    }
    func testDraggingCreatesTimeForAProject() async throws {
      await showCalendar()
      let (blocks, tasks) = (store.data.blocks.count, store.data.tasks.count)
      // Friday, 10:30 to 12:00, for the only project.
      store.data.projects.removeAll { $0.id != store.data.projects[2].id }
      let project = store.data.projects[0]
      await settle()
      await drag(CGPoint(x: 600, y: 370), CGPoint(x: 600, y: 458), name: "project-drag")
      image("project-task")
      try await clickPopover(165, 40)
      image("project-new")
      // The project is still known after dragging it as an event.
      store.data.projects.append(Project(name: "Other", color: .blue))
      try await clickPopover(115, 40)
      await drag(CGPoint(x: 600, y: 456), CGPoint(x: 600, y: 488), name: "project-as-event")
      await settle(0.5)
      await drag(CGPoint(x: 600, y: 488), CGPoint(x: 600, y: 456), name: "project-as-event-back")
      await settle(0.5)
      try await clickPopover(165, 40)
      XCTAssertEqual(store.data.blocks.count, blocks, "Not saved yet")
      // Its popover has no text field, and the new time can still be stretched to 12:30.
      await drag(CGPoint(x: 600, y: 456), CGPoint(x: 600, y: 488), name: "project-stretch")
      await settle(0.5)
      XCTAssertNotNil(popover, "Goes on editing")
      XCTAssertEqual(store.data.blocks.count, blocks)
      await type("\r")
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.count, tasks)
      let block = try XCTUnwrap(store.data.blocks.last)
      XCTAssertEqual(store.data.blocks.count, blocks + 1)
      XCTAssertEqual(block.projectID, project.id)
      XCTAssertEqual(block.start, store.day(3).addingTimeInterval(10.5 * 3600))
      XCTAssertEqual(block.duration, 120)
      // It stays selected.
      await drag(CGPoint(x: 600, y: 488), CGPoint(x: 600, y: 552), name: "project-stretch-again")
      XCTAssertEqual(store.block(block.id)?.duration, 180)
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
    /// Glides and vertical scrolling only run in a visible window, so it comes to the front briefly.
    private func comeToFront() async throws {
      window.level = .floating
      window.orderFrontRegardless()
      await settle(0.5)
      try XCTSkipUnless(window.occlusionState.contains(.visible), "Needs a visible window, so an unlocked screen")
    }
    func testGlideIsSmoothAndEndsOnAWholeDay() async throws {
      try await comeToFront()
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
      try await comeToFront()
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
      XCTAssertEqual(store.data.tasks.last?.title, "Tea!", "Typing goes on where it stopped")
      XCTAssertEqual(store.data.tasks.last?.minutes, 90)
      // Clicking a new task finishes it.
      await click(719, 700)
      await type("Read")
      await click(719, 700)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.last?.title, "Read")
      XCTAssertEqual(store.data.tasks.count, count + 3)
    }
    func testScrollingRightAfterStretchingANewTask() async throws {
      await click(600, 700)
      await type("Tea")
      // Everything arrives at once, before the popover is back.
      mouse(.leftMouseDown, 600, 744)
      mouse(.leftMouseDragged, 600, 764)
      mouse(.leftMouseDragged, 600, 776)
      mouse(.leftMouseUp, 600, 776)
      NSApp.postEvent(scroll(-30, 0), atStart: false)
      await settle(0.8)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.tasks.last?.title, "Tea")
      XCTAssertEqual(store.data.tasks.last?.minutes, 90)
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
    func testPlanningANewTaskGoesOnTyping() async throws {
      _ = await openProject()
      await doubleClick(200, 270)
      await type("\r")
      await type("C")
      image("repeat-new")
      await click(142, 379)
      image("repeat-new-open")
      // The rhythm is the last thing in the popover. Its menu cannot be used from here.
      XCTAssertNotNil(popover)
      await click(400, 700)
      XCTAssertNil(popover)
      await type("lean")
      image("repeat-new-set")
      await click(400, 700)
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Clean")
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
      await click(156, 304)
      image("outline-time")
      XCTAssertNil(task("A")?.start)
      // Other time, above the deadline. How many times there are depends on the time of day.
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 120)
      image("outline-time-picked")
      await click(400, 700)
      XCTAssertNil(popover)
      XCTAssertNotNil(task("A")?.start)
      await type("1")
      // Closing the row above moves this one up under the second click.
      await doubleClick(200, 346)
      XCTAssertNil(popover, "The second click must not press a button")
      await type("2\r")
      XCTAssertEqual(outline(project), ["A1", "B2", ""])
      // A time set on a new task belongs to its creation.
      await type("C")
      image("outline-new")
      await click(156, 392)
      image("outline-new-time")
      // Other time, above the deadline. How many times there are depends on the time of day.
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 120)
      await click(400, 700)
      await type("3")
      await click(400, 700)
      XCTAssertNotNil(task("C3")?.start)
      XCTAssertEqual(store.undoTitle, "Undo New Task")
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
      try await clickPopover(80, XCTUnwrap(popover).frame.height - 120)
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
    func testLinesOfATask() async throws {
      let project = await openProject()
      await doubleClick(200, 233)
      image("lines-empty")
      // Shift-Return goes from line to line. Return is a line break in the notes and adds a tag.
      await type("1\u{0b}First\rSecond\u{0b}home,er\rx\u{0b}2")
      image("lines-typed")
      XCTAssertEqual(store.data.tasks[0].notes, "", "Nothing is saved while typing")
      await type("\r")
      let task = store.data.tasks[0]
      XCTAssertEqual(task.title, "A12")
      XCTAssertEqual(task.notes, "First\nSecond")
      XCTAssertEqual(task.tags, ["er", "home", "x"])
      XCTAssertEqual(outline(project), ["A12", "", "B"])
      // The same for a new task, without waiting for each field to appear.
      await type("C\u{0b}Note\u{0b}er\r\r", pause: 0)
      XCTAssertEqual(outline(project), ["A12", "C", "", "B"])
      XCTAssertEqual(store.data.tasks[1].notes, "Note")
      XCTAssertEqual(store.data.tasks[1].tags, ["er"])
      await type("\u{1b}")
      await click(400, 800)
      await click(200, 233)
      image("lines-selected")
      while store.canUndo { store.undo() }
      XCTAssertEqual(outline(project), ["A", "B"])
      XCTAssertEqual(store.data.tasks[0].notes, "")
    }
    func testLinesInTheCard() async throws {
      await click(600, 380)
      await type("Call\u{0b}Note\rMore\u{0b}home\r")
      image("card-lines")
      await type("\u{0b}!\r")
      XCTAssertNil(popover)
      let task = try XCTUnwrap(store.data.tasks.last)
      XCTAssertEqual(task.title, "Call!")
      XCTAssertEqual(task.notes, "Note\nMore")
      XCTAssertEqual(task.tags, ["home"])
    }
    func testNotesOfAReminderInTheInbox() async throws {
      store = Store(service: FakeCalendarService())
      store.data.sync.sources = [
        SyncSource(id: "list", kind: .reminders, title: "Errands", account: "", color: 0)
      ]
      store.data.sync.enabled = [.reminders]
      let task = store.addTask("Milk")
      store.update(task.id) { ($0.reminderID, $0.listID) = ("r", "list") }
      let due = store.addTask("Plan me", start: store.day(1).addingTimeInterval(36_000))
      store.update(due.id) { ($0.deadline, $0.important) = (store.day(3), true) }
      XCTAssertTrue(store.isSyncedReminder(try XCTUnwrap(store.task(task.id))))
      await show(InboxScreen())
      await click(300, 125)
      image("inbox-planned")
      await settle(0.6)
      await doubleClick(300, 205)
      image("inbox-reminder")
      // Its title belongs to Apple Reminders, so typing starts in the notes.
      await type("Oat\u{0b}home\r\u{0b}!")
      // Undo saves what is typed first and takes back only that.
      store.undo()
      XCTAssertEqual(store.task(task.id)?.notes, "")
      store.redo()
      XCTAssertEqual(store.task(task.id)?.title, "Milk")
      XCTAssertEqual(store.task(task.id)?.notes, "Oat!")
      XCTAssertEqual(store.task(task.id)?.tags, ["home"])
    }
    func testClicksBetweenLines() async throws {
      _ = await openProject()
      await doubleClick(200, 233)
      await click(200, 257)
      await type("Note")
      await click(200, 281)
      await type("home")
      await click(300, 233)
      await type("1")
      image("lines-clicked")
      // The first Escape leaves the notes, the second one drops the changes.
      await click(200, 257)
      await type("!\u{1b}")
      XCTAssertEqual(store.data.tasks[0].title, "A")
      await type("2")
      await click(400, 800)
      XCTAssertEqual(store.data.tasks[0].title, "A12")
      XCTAssertEqual(store.data.tasks[0].notes, "Note!")
      XCTAssertEqual(store.data.tasks[0].tags, ["home"])
      await settle(0.6)
      await doubleClick(200, 233)
      await type("3\u{1b}")
      XCTAssertEqual(store.data.tasks[0].title, "A12")
    }
    func testInboxIsEditedLikeAProject() async throws {
      store = Store(service: FakeCalendarService())
      store.data.projects = [Project(name: "P", color: .blue)]
      for title in ["Old", "New"] { store.addTask(title) }
      await show(InboxScreen())
      await settle(0.5)
      image("inbox")
      await click(300, 118)
      image("inbox-selected")
      XCTAssertNil(popover)
      await settle(0.5)
      await doubleClick(300, 118)
      image("inbox-edit")
      await type("er\u{0b}Note\u{0b}home\r\r")
      XCTAssertEqual(store.data.tasks[1].title, "Newer")
      XCTAssertEqual(store.data.tasks[1].notes, "Note")
      XCTAssertEqual(store.data.tasks[1].tags, ["home"])
      // Return went on with a new task on top.
      XCTAssertNotNil(store.draftID)
      await type("Third\rFourth")
      image("inbox-new")
      await type("\u{1b}")
      XCTAssertEqual(store.inbox.roots.map(\.title), ["Fourth", "Third", "Newer", "Old"])
      XCTAssertNil(store.draftID)
      // Tab puts a new one below the task it was started from.
      await doubleClick(300, 118)
      await type("\rStep\t\r\u{1b}")
      let fourth = try XCTUnwrap(store.data.tasks.first { $0.title == "Fourth" })
      XCTAssertEqual(store.children(fourth.id).map(\.title), ["Step"])
      while store.task(fourth.id)?.title == "Fourth", !store.children(fourth.id).isEmpty {
        store.undo()
      }
      await click(400, 800)
      // And an existing one below the task above.
      let (newer, third) = (store.data.tasks[1], store.data.tasks[2])
      await click(300, 190)
      image("inbox-second")
      await type("\t")
      image("inbox-tab")
      XCTAssertEqual(store.task(newer.id)?.parentID, third.id)
      await pressCommandD()
      XCTAssertNil(store.task(newer.id))
    }
    func testCommandDInTheInboxSkipsATaskJustTickedOff() async throws {
      store = Store(service: FakeCalendarService())
      for title in ["C", "B", "A"] { store.addTask(title) }
      await show(InboxScreen())
      await settle(0.5)
      await click(52, 155)
      XCTAssertEqual(store.data.tasks.filter(\.done).map(\.title), ["B"])
      await click(300, 118)
      await pressCommandD()
      XCTAssertEqual(store.data.tasks.map(\.title), ["C", "B"])
      await settle(1.8)
      await pressCommandD()
      XCTAssertEqual(store.data.tasks.map(\.title), ["B"], "C was selected and still is")
    }
    func testHoldingCommandDDeletesOneTask() async throws {
      let project = await openProject()
      store.addTask("C", projectID: project)
      await settle()
      await click(200, 233)
      // Through the queue of the app, so that the current event is the one of the shortcut.
      for isRepeat in [false, true, true] {
        NSApp.postEvent(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: isRepeat,
            keyCode: 2)!, atStart: false)
        await settle()
      }
      XCTAssertEqual(outline(project), ["B", "C"])
    }
    func testLinksInNotes() async throws {
      let project = await openProject()
      store.setNotes(
        store.data.tasks[0].id, from: "", to: "example.com/task is worth reading\nSecond line")
      store.addNote("https://example.com/note", projectID: project)
      var opened: [String] = []
      await show(
        ProjectScreen(projectID: project).environment(
          \.openURL,
          OpenURLAction {
            opened.append($0.absoluteString)
            return .handled
          }))
      await click(300, 233)
      await settle(0.6)
      image("links")
      await click(150, 255)
      XCTAssertEqual(opened, ["https://example.com/task"])
      XCTAssertNil(popover)
      // Next to the link it is still a row.
      await doubleClick(400, 255)
      image("links-edit")
      await type("!")
      await click(400, 800)
      XCTAssertEqual(store.data.tasks[0].title, "A!")
      await click(1025, 270)
      XCTAssertEqual(opened.last, "https://example.com/note")
    }
    func testNotesOfAFinishedTask() async throws {
      _ = await openProject()
      store.setNotes(store.data.tasks[0].id, from: "", to: "Kept for later")
      store.toggleDone(store.data.tasks[0])
      await settle(0.6)
      await click(200, 233)  // "1 done"
      await click(200, 262)
      image("done-selected")
      await settle(0.6)
      // It can be edited like any other.
      await doubleClick(200, 262)
      await type("!\u{0b}!")
      await click(400, 800)
      XCTAssertEqual(store.data.tasks[0].title, "A!")
      XCTAssertEqual(store.data.tasks[0].notes, "Kept for later!")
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
      store.data.searchOrder = .project
      await settle(0.4)
      image("search-project")
      store.data.searchOrder = .match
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
      await doubleClick(200, 233)
      await type("\u{0b}Typed")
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
      await click(900, 176)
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
    func testFocusHistoryPopover() async throws {
      window.contentView = HostView(
        rootView: FocusPanel(page: .history).frame(width: 320)
          .frame(maxWidth: .infinity, alignment: .trailing).environment(store)
          .preferredColorScheme(.dark).foregroundStyle(.white).background(.black))
      await settle()
      let count = store.data.log.count
      func add() async {
        await click(1176, 86)
        await settle(0.6)
      }
      // Return picks the found task first. Escape then drops the finished form.
      await add()
      XCTAssertNotNil(popover)
      await type("groceries\r")
      await settle(0.6)
      image("history-add")
      XCTAssertNotNil(popover)
      await type("\u{1b}")
      await settle(0.6)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.log.count, count)
      // A second Return adds the time.
      await add()
      await type("groceries\r")
      await settle(0.6)
      await type("\r")
      await settle(0.6)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.log.count, count + 1)
      XCTAssertEqual(store.task(store.data.log.last?.taskID)?.title, "Groceries")
      // Clicking away keeps an unfinished form for later and saves a finished one.
      await add()
      await click(300, 700)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.log.count, count + 1)
      await add()
      await type("wrap\r")
      await settle(0.6)
      await click(300, 700)
      XCTAssertNil(popover)
      XCTAssertEqual(store.data.log.count, count + 2)
      // Rows open the same form, and closing it unchanged is not an edit.
      let steps = store.history.undo.count
      await click(1000, 145)
      XCTAssertNil(popover, "The running timer cannot be edited")
      await click(1000, 340)
      image("history-row")
      XCTAssertNotNil(popover)
      await click(300, 700)
      XCTAssertEqual(store.history.undo.count, steps)
    }
    func testCalendarEventsCannotBeDragged() async {
      let before = store.data.events.map(\.start)
      await drag(CGPoint(x: 230, y: 390), CGPoint(x: 587, y: 600), name: "event-drag")
      XCTAssertEqual(store.data.events.map(\.start), before)
    }
  }
#endif
