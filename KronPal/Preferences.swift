import SwiftUI

#if os(macOS)
  struct Preferences: View {
    var body: some View {
      TabView {
        Tab("General", systemImage: "gearshape") { GeneralPreferences() }
        Tab("Calendar", systemImage: "calendar") { SyncPreferences(kind: .calendar) }
        Tab("Reminders", systemImage: "checklist") { SyncPreferences(kind: .reminders) }
        Tab("AI", systemImage: "sparkles") { AssistantPreferences() }
      }.frame(width: 460, height: 460)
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
          Toggle("Play a sound when you complete a task", isOn: $store.data.sounds)
          if store.data.sounds {
            Picker("Sound", selection: $store.data.soundStyle) {
              ForEach(SoundStyle.allCases, id: \.self) { Text($0.name) }
            }.onChange(of: store.data.soundStyle) { _, style in Feedback.play(style, .task(0)) }
            LabeledContent("Listen") {
              HStack {
                Button("Task") { Feedback.play(store.data.soundStyle, .task(0)) }
                Button("Group") { Feedback.play(store.data.soundStyle, .group) }
                Button("Project") { Feedback.play(store.data.soundStyle, .project) }
              }
            }
          }
        } header: {
          Text("Tasks")
        } footer: {
          Text("Finishing every task in a group or project has a sound of its own.")
            .foregroundStyle(.secondary)
        }
        Section {
          Picker("Remind me that the timer is running", selection: $store.data.reminderInterval) {
            Text("Never").tag(Int?.none)
            Divider()
            ForEach(ReminderSound.intervals, id: \.self) {
              Text("Every \($0) minutes").tag(Int?.some($0))
            }
          }
          if store.data.reminderInterval != nil {
            Picker("Sound", selection: $store.data.reminderSound) {
              ForEach(ReminderSound.allCases, id: \.self) { Text($0.name) }
            }.onChange(of: store.data.reminderSound) { _, sound in Feedback.play(sound) }
            LabeledContent("Listen") {
              Button("Play") { Feedback.play(store.data.reminderSound) }
            }
          }
        } header: {
          Text("Timer")
        } footer: {
          Text("Plays a calm chime while you focus. Paused time does not count.")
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
          if let error = store.errorMessage { Text(error).foregroundStyle(KP.urgent) }
        } footer: {
          Text(
            kind == .calendar
              ? "Shows your events next to your tasks. KronPal never changes them."
              : "Imports open reminders as tasks and syncs completion both ways. Tasks you planned "
                + "or worked on stay when you turn off their list."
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
