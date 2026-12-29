import SwiftUI

#if os(macOS)
  struct NotificationPreferences: View {
    @Environment(Store.self) private var store
    @State private var access = SystemNotices.Access.unknown
    var body: some View {
      @Bindable var store = store
      Form {
        Section {
          Toggle(
            "Send notifications",
            isOn: Binding(
              get: { store.data.notifications },
              set: { on in
                store.data.notifications = on
                if on { Task { await ask() } }
              }))
          if store.data.notifications, access == .denied {
            HStack {
              Text("macOS does not allow notifications from KronPal.").foregroundStyle(KP.urgent)
              Spacer()
              Button("Open System Settings") {
                if let url = URL(
                  string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
                {
                  NSWorkspace.shared.open(url)
                }
              }
            }
          }
          if store.data.notifications, access == .unknown {
            HStack {
              Text("Not allowed on this Mac yet.").foregroundStyle(.secondary)
              Spacer()
              Button("Allow") { Task { await ask() } }
            }
          }
        } footer: {
          Text("They also arrive while KronPal is closed.").foregroundStyle(.secondary)
        }
        if store.data.notifications {
          Section {
            Toggle("When a planned task starts", isOn: $store.data.notifyTasks)
            Picker("Before an event", selection: $store.data.notifyEvents) {
              Text("Never").tag(Int?.none)
              Divider()
              ForEach(Store.eventLeads, id: \.self) {
                Text($0 == 0 ? "When it starts" : KP.duration($0) + " before").tag(Int?.some($0))
              }
            }
            Toggle("When a deadline with a time is reached", isOn: $store.data.notifyDeadlines)
          } footer: {
            Text(
              "While KronPal is open, its alarm rings for tasks instead if it is on. To not hear "
                + "about events and reminders twice, turn off the notifications of Apple Calendar "
                + "and Reminders in System Settings."
            ).foregroundStyle(.secondary)
          }
        }
      }.formStyle(.grouped).disabled(!store.isSaved)
        .task { if store.isSaved { access = await SystemNotices.shared.access() } }
        // The system ignores what it gets before it is allowed.
        .onChange(of: access) { if access == .allowed { store.noticesReset = true } }
        // Back from System Settings.
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
          guard store.isSaved else { return }
          Task { access = await SystemNotices.shared.access() }
        }
    }
    private func ask() async {
      // The demo must not ask for the real app.
      guard store.isSaved else { return }
      access = await SystemNotices.shared.request()
    }
  }
#endif
