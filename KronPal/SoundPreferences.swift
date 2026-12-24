import SwiftUI

#if os(macOS)
  /// Lists every sound with play buttons, so they can be compared before picking one.
  struct SoundPreferences: View {
    @Environment(Store.self) private var store
    var body: some View {
      @Bindable var store = store
      Form {
        Section {
          Toggle("Play a sound when you complete a task", isOn: $store.data.sounds)
          ForEach(SoundStyle.allCases, id: \.self) { style in
            SoundRow(
              name: style.name, detail: style.detail, selected: store.data.soundStyle == style,
              cues: [
                ("Task", { Feedback.play(style, .task(0)) }),
                ("Group", { Feedback.play(style, .group) }),
                ("Project", { Feedback.play(style, .project) }),
              ]
            ) { store.data.soundStyle = style }
          }
        } header: {
          Text("Completed tasks")
        } footer: {
          Text("Group and Project play when you finish every task in one.")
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
          ForEach(ReminderSound.allCases, id: \.self) { reminder in
            SoundRow(
              name: reminder.name, detail: reminder.detail,
              selected: store.data.reminderSound == reminder,
              cues: [("Play", { Feedback.play(reminder) })]
            ) { store.data.reminderSound = reminder }
          }
        } header: {
          Text("Timer reminder")
        } footer: {
          Text("Plays while you focus. Paused time does not count.").foregroundStyle(.secondary)
        }
      }.formStyle(.grouped)
    }
  }

  /// Playing a sound does not pick it. Picking it plays the first cue.
  private struct SoundRow: View {
    let name: String
    let detail: String
    let selected: Bool
    let cues: [(title: String, play: () -> Void)]
    let pick: () -> Void
    var body: some View {
      HStack(spacing: 6) {
        Button {
          pick()
          cues.first?.play()
        } label: {
          HStack(spacing: 8) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(selected ? KP.focus : .secondary)
            VStack(alignment: .leading, spacing: 1) {
              Text(name)
              Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }.lineLimit(1).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        ForEach(cues, id: \.title) { cue in
          Button(action: cue.play) {
            HStack(spacing: 4) {
              Image(systemName: "play.fill").font(.system(size: 8))
              Text(cue.title)
            }
          }.controlSize(.small).fixedSize()
            .accessibilityLabel(cue.title == "Play" ? "Play \(name)" : "Play \(name), \(cue.title)")
        }
      }
    }
  }
#endif
