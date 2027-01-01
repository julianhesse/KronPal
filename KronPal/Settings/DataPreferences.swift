import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  struct DataPreferences: View {
    @Environment(Store.self) var store
    @State private var deletions: [Database.Deletion] = []
    @State private var error: String?
    @State private var importing: URL?

    var body: some View {
      let folder = store.openFolder
      if !store.isSaved, let file = store.storageURL {
        Form {
          Section("Saving is disabled") {
            Text(store.storageError ?? "")
            if let error { Text(error).foregroundStyle(KP.urgent) }
            Button("Show Data Folder") { show(file.deletingLastPathComponent()) }
            Button("Export New Changes…") { attempt { _ = try store.exportJSON() } }
          }
          Section("Backups") {
            Button("Show Backups") { store.backupFolder.map(show) }.disabled(store.backups.isEmpty)
            Button("Restore from Backup…") { pickImport() }.disabled(!store.locked)
          }
        }.formStyle(.grouped)
          .confirmationDialog(
            "Start again from “\(importing?.lastPathComponent ?? "")”?",
            isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
            presenting: importing
          ) { url in
            Button("Move Original Aside and Restore", role: .destructive) {
              attempt {
                try store.recover(from: url)
                store.errorMessage = "Backup restored. Reopen KronPal to start notifications and AI connections."
              }
            }
          } message: { _ in
            Text("KronPal keeps the original database in the data folder and saves new edits separately in Backups.")
          }
      } else {
        normal(folder)
      }
    }
    private func normal(_ folder: OpenFolder) -> some View {
      Form {
        if let error { Text(error).foregroundStyle(KP.urgent) }
        Section {
          if let target = folder.target {
            LabeledContent(target.path(percentEncoded: false)) {
              Button("Show") { show(target) }
              Button("Stop") { folder.stop() }
            }
          }
          Button(folder.url == nil ? "Choose folder…" : "Change folder…") { chooseFolder() }
          if let error = folder.error { Text(error).foregroundStyle(KP.urgent) }
        } header: {
          Text("Open folder")
        } footer: {
          Text(
            "Keeps a readable copy of everything in a folder of your choice, as JSON, Markdown, "
              + "CSV and calendar files. KronPal does not read changes made there."
          ).foregroundStyle(.secondary)
        }
        Section {
          LabeledContent("All your data in one file") {
            Button("Export…") { attempt { _ = try store.exportJSON() } }
            Button("Import…") { pickImport() }
          }
          LabeledContent("Backups") {
            let backups = store.backups
            Menu("Restore") {
              ForEach(backups, id: \.self) { url in
                Button(url.deletingPathExtension().lastPathComponent) { importing = url }
              }
            }.fixedSize().disabled(backups.isEmpty)
            Button("Show") { store.backupFolder.map(show) }.disabled(backups.isEmpty)
          }
          LabeledContent("Database") {
            Button("Show") { store.database.map { show($0.url) } }
          }
          if let error = store.backupError {
            Text("The last backup failed. \(error)").foregroundStyle(KP.urgent)
          }
        } footer: {
          Text("KronPal makes a backup every day and keeps the last 30.").foregroundStyle(.secondary)
        }
        if !deletions.isEmpty {
          Section {
            ForEach(deletions) { item in
              LabeledContent {
                Button("Restore") { attempt { try store.restore(item) } }
              } label: {
                Text(item.title.isEmpty ? "Untitled" : item.title).lineLimit(1)
                Text(
                  item.date.formatted(date: .abbreviated, time: .shortened)
                    + (item.count > 1 ? ", with \(item.count - 1) more" : ""))
              }
            }
          } header: {
            Text("Recently deleted")
          } footer: {
            Text("Deleted for good after 30 days.").foregroundStyle(.secondary)
          }
        }
      }.formStyle(.grouped).disabled(!store.isSaved)
        .onAppear(perform: refresh)
        .onChange(of: store.data.tasks) { refresh() }
        .onChange(of: store.data.projects) { refresh() }
        .onChange(of: store.data.notes) { refresh() }
        .confirmationDialog(
          "Replace everything in KronPal with “\(importing?.lastPathComponent ?? "")”?",
          isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
          presenting: importing
        ) { url in
          Button("Replace", role: .destructive) { attempt { try store.importFile(url) } }
        } message: { _ in
          Text("Your current data is backed up first.")
        }
    }
    private func refresh() { deletions = (try? store.database?.deletions()) ?? [] }
    private func attempt(_ action: () throws -> Void) {
      do {
        try action()
        error = nil
      } catch { self.error = error.localizedDescription }
      refresh()
    }
    private func show(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    private func chooseFolder() {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.message = "KronPal creates a folder named “KronPal” in there."
      panel.prompt = "Choose"
      if panel.runModal() == .OK, let url = panel.url { store.openFolder.choose(url) }
    }
    private func pickImport() {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.json]
      if !store.isSaved { panel.directoryURL = store.backupFolder }
      if panel.runModal() == .OK { importing = panel.url }
    }
  }

  extension Store {
    func exportJSON() throws -> Bool {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.nameFieldStringValue = "kronpal.json"
      guard panel.runModal() == .OK, let url = panel.url else { return false }
      try exportJSON(to: url)
      return true
    }
    func exportJSON(to url: URL) throws {
      finishEditing()
      // Files leave out the running timer, so its time so far has to be in the log.
      if ownsTimer { checkpoint() }
      try Portable.encode(withoutDraft(data), DateFormat(calendar)).write(to: url, options: .atomic)
    }
  }
#endif
