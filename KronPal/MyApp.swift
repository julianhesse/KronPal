import Combine
import SwiftUI

#if os(macOS)
  import EventKit
#endif

@main struct MyApp: App {
  @State private var store: Store
  private let ticker: AnyCancellable
  #if os(macOS)
    private let termination: AnyCancellable
    private let calendarChanges: AnyCancellable
  #endif
  init() {
    let initial = Store.launch()
    _store = State(initialValue: initial)
    ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { _ in
      initial.tick()
    }
    #if os(macOS)
      termination = NotificationCenter.default.publisher(
        for: NSApplication.willTerminateNotification
      ).sink { _ in initial.checkpoint() }
      calendarChanges = NotificationCenter.default.publisher(for: .EKEventStoreChanged)
        .debounce(for: .seconds(1), scheduler: RunLoop.main)
        .sink { _ in Task { @MainActor in await initial.refreshConnection() } }
      Task { @MainActor in await initial.refreshConnection() }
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
        store.checkpoint()
        NSApp.terminate(nil)
      }
    }
  }
  struct Preferences: View {
    @Environment(Store.self) var store
    func time(_ open: Bool) -> Binding<Date> {
      Binding(
        get: {
          store.calendar.date(
            bySettingHour: (open ? store.data.openMinute : store.data.closeMinute) / 60,
            minute: (open ? store.data.openMinute : store.data.closeMinute) % 60, second: 0,
            of: store.today)!
        },
        set: { date in
          let n =
            store.calendar.component(.hour, from: date) * 60
            + store.calendar.component(.minute, from: date)
          if open && n < store.data.closeMinute { store.data.openMinute = n }
          if !open && n > store.data.openMinute { store.data.closeMinute = n }
        })
    }
    var body: some View {
      Form {
        Section("Working hours") {
          DatePicker("Start", selection: time(true), displayedComponents: .hourAndMinute)
          DatePicker("End", selection: time(false), displayedComponents: .hourAndMinute)
        }
        Button(
          store.connected ? "Refresh Calendar and Reminders" : "Connect Calendar and Reminders"
        ) { Task { await store.connect() } }
        if let error = store.errorMessage { Text(error).foregroundStyle(KP.urgent) }
      }.formStyle(.grouped).frame(width: 440, height: 310)
    }
  }
#endif
