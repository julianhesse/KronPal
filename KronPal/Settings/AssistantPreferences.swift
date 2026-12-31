import SwiftUI

#if os(macOS)
  struct AssistantPreferences: View {
    @Environment(Store.self) var store
    /// The app itself, started by the AI app as its connection to KronPal.
    private var program: String { Bundle.main.executablePath ?? "" }
    /// Opened right after downloading, macOS runs an app from a hidden folder with another path each
    /// time, so a copied one would soon lead nowhere.
    static func isTemporary(_ path: String) -> Bool { path.contains("/AppTranslocation/") }
    private var command: String {
      let quoted = "'" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
      return "claude mcp add --scope user kronpal -- \(quoted) --mcp"
    }
    private var configuration: String {
      let server: [String: Any] = ["command": program, "args": ["--mcp"]]
      let data = try? JSONSerialization.data(
        withJSONObject: ["mcpServers": ["kronpal": server]],
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
      return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    var body: some View {
      @Bindable var store = store
      Form {
        Section {
          Toggle("Allow AI apps to use KronPal", isOn: $store.data.assistant.enabled)
        } footer: {
          Text(
            "Connected AI apps can read your projects, tasks, tags and calendar while KronPal is "
              + "open. They can add tasks, and schedule, move or unschedule existing ones. They "
              + "cannot delete anything. What they read may be sent to the company behind the AI."
          ).foregroundStyle(.secondary)
        }
        if store.data.assistant.enabled {
          Section {
            Toggle("Share event names", isOn: $store.data.assistant.eventNames)
          } footer: {
            Text("When this is off, AI apps only see when you are busy.")
              .foregroundStyle(.secondary)
          }
          Section {
            Toggle("Share task notes", isOn: $store.data.assistant.taskNotes)
          } footer: {
            Text("When this is off, AI apps only see which tasks have notes, but not the text.")
              .foregroundStyle(.secondary)
          }
          if Self.isTemporary(program) {
            Section("Connect") {
              Text(
                "Move KronPal to the Applications folder and open it from there first. Then you can "
                  + "connect AI apps here.")
            }
          } else {
            connect
          }
        }
      }.formStyle(.grouped)
    }
    private var connect: some View {
      Section {
        LabeledContent("Claude Code") { CopyButton(title: "Copy command", text: command) }
        LabeledContent("Claude and other apps") {
          CopyButton(title: "Copy configuration", text: configuration)
        }
      } header: {
        Text("Connect")
      } footer: {
        Text(
          "Run the command in Terminal, or add the configuration to the MCP settings of "
            + "your AI app. You only need to do this once."
        ).foregroundStyle(.secondary)
      }
    }
  }

  private struct CopyButton: View {
    let title: String, text: String
    @State private var copied = false
    var body: some View {
      Button(copied ? "Copied" : title) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
      }.task(id: copied) {
        guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
        copied = false
      }
    }
  }
#endif
