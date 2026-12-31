import SwiftUI

extension SyncKind {
  var noAccessText: String {
    self == .calendar
      ? "KronPal has no access to Calendar any more. The events you see may be out of date."
      : "KronPal has no access to Reminders any more. Tasks are not synced until you allow it again."
  }
}

#if os(macOS)
  struct Preferences: View {
    @Environment(Store.self) var store
    var body: some View {
      @Bindable var store = store
      TabView(selection: $store.settingsTab) {
        Tab("General", systemImage: "gearshape", value: "General") { GeneralPreferences() }
        Tab("Sounds", systemImage: "speaker.wave.2", value: "Sounds") { SoundPreferences() }
        Tab("Notifications", systemImage: "bell", value: "Notifications") { NotificationPreferences() }
        Tab("Calendar", systemImage: "calendar", value: "Calendar") { SyncPreferences(kind: .calendar) }
        Tab("Reminders", systemImage: "checklist", value: "Reminders") { SyncPreferences(kind: .reminders) }
        Tab("Data", systemImage: "externaldrive", value: "Data") { DataPreferences() }
        Tab("AI", systemImage: "sparkles", value: "AI") { AssistantPreferences() }
      }.frame(width: 520, height: 460)
    }
  }
  private struct GeneralPreferences: View {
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
      @Bindable var store = store
      Form {
        Section("Working hours") {
          DatePicker("Start", selection: time(true), displayedComponents: .hourAndMinute)
          DatePicker("End", selection: time(false), displayedComponents: .hourAndMinute)
        }
        Section {
          Toggle("Open picture in picture when I switch apps", isOn: $store.data.autoPip)
        } header: {
          Text("Focus")
        } footer: {
          Text("Shows your timer while a task is in focus, and closes when you come back.")
            .foregroundStyle(.secondary)
        }
        Section {
          LabeledContent("Scroll speed while dragging") {
            HStack {
              Slider(value: $store.data.dragScrollSpeed, in: 0.25...2.5, step: 0.25) {
                Text("Scroll speed while dragging")
              }.labelsHidden()
              Text(store.data.dragScrollSpeed.formatted() + "×").monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            }
          }
          if store.data.dragScrollSpeed != 1 {
            Button("Reset to default") { store.data.dragScrollSpeed = 1 }
          }
        } header: {
          Text("Projects")
        } footer: {
          Text("How fast the list moves when you drag a task or group near its top or bottom edge.")
            .foregroundStyle(.secondary)
        }
      }.formStyle(.grouped)
    }
  }

  /// Connects one of Apple's apps and picks what to sync from it.
  struct SyncPreferences: View {
    @Environment(Store.self) var store
    let kind: SyncKind
    @State private var loading = false

    var body: some View {
      let on = store.connected(kind)
      let sources = store.sources(kind)
      Form {
        Section {
          Toggle(
            kind == .calendar ? "Sync Apple Calendar" : "Sync Apple Reminders",
            isOn: Binding(
              get: { on || loading },
              set: { if $0 { connect() } else { store.disconnect(kind) } })
          ).disabled(loading)
          if store.noAccess.contains(kind) {
            HStack {
              Text(kind.noAccessText).foregroundStyle(KP.urgent)
              Spacer()
              AccessButton(kind: kind)
            }
          }
          if let error = store.syncErrors[kind] { Text(error).foregroundStyle(KP.urgent) }
        } footer: {
          Text(
            kind == .calendar
              ? "Shows your events next to your tasks. What you change here also changes in Apple "
                + "Calendar. Events with guests can only be changed there."
              : "Imports open reminders as tasks and syncs completion both ways. Change titles "
                + "and deadlines in Apple Reminders. Tasks you planned or worked on stay when "
                + "you turn off their list."
          ).foregroundStyle(.secondary)
        }
        if on {
          ForEach(accounts(sources), id: \.self) { account in
            Section(account) {
              ForEach(sources.filter { $0.account == account }) { SourceRow(source: $0) }
            }
          }
          Section { Button("Refresh now") { connect() }.disabled(loading) }
        }
      }.formStyle(.grouped)
    }
    private func accounts(_ sources: [SyncSource]) -> [String] {
      Set(sources.map(\.account)).sorted()
    }
    private func connect() {
      loading = true
      Task {
        await store.connect(kind)
        loading = false
      }
    }
  }

  /// Leads to where the user can give access back.
  struct AccessButton: View {
    @Environment(Store.self) private var store
    let kind: SyncKind
    var body: some View {
      Button("Open System Settings") {
        Task {
          // Asks if macOS never did, as KronPal is not listed there before. Otherwise this does
          // nothing without access.
          await store.connect(kind)
          let pane = kind == .calendar ? "Privacy_Calendars" : "Privacy_Reminders"
          guard store.noAccess.contains(kind),
            let url = URL(
              string: "x-apple.systempreferences:com.apple.preference.security?" + pane)
          else { return }
          NSWorkspace.shared.open(url)
        }
      }
    }
  }

  private struct SourceRow: View {
    @Environment(Store.self) var store
    let source: SyncSource
    @State private var picking = false

    var body: some View {
      HStack {
        Toggle(
          source.title,
          isOn: Binding(
            get: { !store.data.sync.excluded.contains(source.id) },
            set: { on in
              store.setSynced(source, on)
              if on { Task { await store.refreshConnection() } }
            })
        ).toggleStyle(.checkbox)
        Spacer()
        Button {
          picking = true
        } label: {
          Circle().fill(store.tone(source).ink).frame(width: 14, height: 14)
            .padding(4).contentShape(Circle())
        }.buttonStyle(.plain).help("Change color").accessibilityLabel("Color of \(source.title)")
          .popover(isPresented: $picking, arrowEdge: .trailing) { palette }
      }
    }
    private var palette: some View {
      let picked = store.data.sync.colors[source.id]
      return VStack(alignment: .leading, spacing: 12) {
        ColorPalette(selection: picked, fallback: Hue(rgb: source.color), pick: pick)
          .frame(width: ColorPalette.width)
        Divider()
        HStack(spacing: 8) {
          Swatch(
            color: Tone(rgb: source.color).ink, selected: picked == nil, name: "Default color"
          ) {
            pick(nil)
          }
          Text(source.kind == .calendar ? "Same as Apple Calendar" : "Same as Apple Reminders")
        }
      }.padding(14)
    }
    private func pick(_ hue: Hue?) {
      store.data.sync.colors[source.id] = hue
      // A custom color is adjusted step by step, so stay open for it.
      if hue?.isCustom != true { picking = false }
    }
  }
#endif
