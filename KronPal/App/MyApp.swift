import Combine
import SwiftUI

#if os(macOS)
  import EventKit
#endif

@main enum Main {
  static func main() {
    #if os(macOS)
      // Started by an AI app: only pass its requests on, without opening a second KronPal.
      if CommandLine.arguments.contains("--mcp") { AssistantLink.runServer() }
    #endif
    MyApp.main()
  }
}

struct MyApp: App {
  @State private var store: Store
  private let ticker: AnyCancellable
  #if os(macOS)
    @NSApplicationDelegateAdaptor(QuitDelegate.self) private var delegate
    private let termination: AnyCancellable
    private let calendarChanges: AnyCancellable
    private let switches: [AnyCancellable]
    private let travels: AnyCancellable
  #endif
  init() {
    let initial = Store.launch()
    _store = State(initialValue: initial)
    initial.onComplete = { [weak initial] in
      guard let data = initial?.data else { return }
      Feedback.completed($0, finished: $1?.milestone, style: data.sounds ? data.soundStyle : nil)
    }
    initial.onReminder = { [weak initial] in
      if let sound = initial?.data.reminderSound { Feedback.play(sound) }
    }
    #if os(macOS)
      if initial.isSaved { SystemNotices.shared.start() }
      let notifier = initial.isSaved ? Notifier(initial, SystemNotices.shared) : nil
    #endif
    ticker = Timer.publish(every: 1, tolerance: 0.1, on: .main, in: .common)
      .autoconnect().sink { _ in
        initial.tick()
        initial.checkAlarm()
        #if os(macOS)
          notifier?.update()
        #endif
      }
    initial.onAlarm = { [weak initial] ringing in
      guard let initial else { return }
      if !ringing {
        Feedback.stopAlarm()
      } else if initial.data.alarmSounds {
        Feedback.play(initial.data.alarmSound)
      }
      #if os(macOS)
        if ringing { FocusPip.shared.alarmRang(initial) }
      #endif
    }
    #if os(macOS)
      termination = NotificationCenter.default.publisher(
        for: NSApplication.willTerminateNotification
      ).sink { _ in
        notifier?.finish()
        initial.openFolder.finish()
      }
      calendarChanges = NotificationCenter.default.publisher(for: .EKEventStoreChanged)
        .debounce(for: .seconds(1), scheduler: RunLoop.main)
        .sink { _ in Task { @MainActor in await initial.refreshConnection() } }
      let center = NotificationCenter.default
      travels = center.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)
        .sink { _ in
          NSTimeZone.resetSystemTimeZone()
          initial.use(.current)
          Task { @MainActor in await initial.refreshConnection() }
        }
      switches = [
        center.publisher(for: NSApplication.didResignActiveNotification)
          .sink { _ in FocusPip.shared.leftApp(initial) },
        center.publisher(for: NSApplication.didBecomeActiveNotification)
          .sink { _ in
            FocusPip.shared.cameBack()
            guard initial.hasUnsent else { return }
            Task { @MainActor in await initial.refreshConnection() }
          },
      ]
      delegate.store = initial
      Task { @MainActor in await initial.refreshConnection() }
      if initial.isSaved {
        AssistantLink.listen(at: AssistantLink.path()) { AssistantTools(store: initial).answer($0) }
      }
    #endif
    #if os(macOS) && DEBUG
      if CommandLine.arguments.contains("--snapshot") {
        Task { @MainActor in await renderSnapshot(initial) }
      }
    #endif
  }
  var body: some Scene {
    #if os(macOS)
      Window("KronPal", id: "main") {
        ContentView().environment(store).preferredColorScheme(.dark)

      }
      .defaultLaunchBehavior(.presented).windowStyle(.hiddenTitleBar).defaultSize(
        width: 1440, height: 900
      ).commands {
        UndoCommands(store: store)
        SearchCommands(store: store)
        PipCommands(store: store)
      }
      Settings { Preferences().environment(store).preferredColorScheme(.dark) }
      MenuBarExtra {
        MenuActions().environment(store)
      } label: {
        if store.current != nil { Text(store.timerText) } else { Image(systemName: "timer") }
      }
    #else
      WindowGroup { ContentView().environment(store).preferredColorScheme(.dark) }
    #endif
  }
}
#if os(macOS)
  private final class QuitDelegate: NSObject, NSApplicationDelegate {
    weak var store: Store?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
      guard let store else { return .terminateNow }
      while !store.quit() {
        let alert = NSAlert()
        alert.messageText = "Your changes haven’t been saved."
        alert.informativeText = store.storageError ?? ""
        if store.isSaved { alert.addButton(withTitle: "Try Again") }
        let export = alert.addButton(withTitle: "Export JSON and Quit…")
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: "Quit Anyway")
        discard.hasDestructiveAction = true
        sender.activate()
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard alert.buttons.indices.contains(index) else { return .terminateCancel }
        let choice = alert.buttons[index]
        if choice === discard { return .terminateNow }
        if choice === export {
          do { return try store.exportJSON() ? .terminateNow : .terminateCancel }
          catch {
            NSAlert(error: error).runModal()
            return .terminateCancel
          }
        }
        if choice === cancel { return .terminateCancel }
      }
      return .terminateNow
    }
  }

  struct MenuActions: View {
    @Environment(Store.self) var store
    @Environment(\.openWindow) var openWindow
    var body: some View {
      if let t = store.current {
        Text(t.title)
        if store.awaySince != nil {
          Button("I was still working") { store.resolveAway(worked: true) }
          Button("Leave the break out") { store.resolveAway(worked: false) }
        }
        Button(store.running ? "Pause" : "Resume") { store.toggleTimer() }
        Button("Complete") { store.complete() }
        PipMenuButton()
      }
      Button("Open KronPal") {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      SettingsLink { Text("Settings") }
      Button("Quit") {
        NSApp.terminate(nil)
      }
    }
  }
#endif
