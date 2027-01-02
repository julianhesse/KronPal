import SwiftUI
import UniformTypeIdentifiers

/// Takes the place of the app when the saved plan could not be opened. Anything entered now would be
/// lost.
struct PhoneStorageProblem: View {
  @Environment(Store.self) private var store
  @State private var picking = false
  @State private var picked: URL?
  @State private var error: String?
  /// The latest changes can still be in the files that SQLite keeps beside the database.
  private var files: [URL] {
    guard let path = store.storageURL?.path else { return [] }
    return ["", "-wal", "-shm"].map { URL(fileURLWithPath: path + $0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(store.storageError ?? "")
          if let error { Text(error).foregroundStyle(KP.urgent) }
          Button("Try Again") { MobileHost.shared.reopen() }
          if !files.isEmpty { ShareLink("Save a Copy", items: files) }
        } footer: {
          Text("Nothing was deleted. Restarting the iPhone or freeing up storage can help.")
        }
        Section("Restore from a backup") {
          ForEach(store.backups, id: \.self) { url in
            Button(url.deletingPathExtension().lastPathComponent) { picked = url }
          }
          Button("Choose a File") { picking = true }
        }
      }.navigationTitle("Your plan could not be opened").navigationBarTitleDisplayMode(.inline)
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): picked = url
      case .failure(let problem): error = problem.localizedDescription
      }
    }
    .alert(
      "Start again from this backup?",
      isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }, presenting: picked
    ) { url in
      Button("Restore", role: .destructive) {
        do { try MobileHost.shared.recover(from: url) } catch {
          self.error = error.localizedDescription
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("“\($0.lastPathComponent)” takes its place. The file that could not be opened is kept.")
    }
  }
}

/// The last changes are only in memory.
struct PhoneSaveProblem: View {
  @Environment(Store.self) private var store
  @State private var exported: ExportedPlan?
  @State private var exporting = false
  var body: some View {
    if store.isSaved, let problem = store.storageError {
      VStack(alignment: .leading, spacing: 10) {
        Label("Not saved", systemImage: "exclamationmark.triangle.fill").font(.headline)
          .foregroundStyle(KP.urgent)
        Text(problem + " Closing KronPal now would lose them.").font(.footnote)
          .foregroundStyle(KP.secondary).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          WideButton(title: "Try again") { store.save() }
          WideButton(title: "Export") {
            do {
              exported = ExportedPlan(data: try store.exportedJSON())
              exporting = true
            } catch { store.errorMessage = error.localizedDescription }
          }
        }
      }.padding(14).background(KP.raised, in: RoundedRectangle(cornerRadius: 24))
        .fileExporter(
          isPresented: $exporting, document: exported, contentType: .json,
          defaultFilename: "kronpal.json"
        ) { result in
          if case .failure(let error) = result { store.errorMessage = error.localizedDescription }
        }
    }
  }
}

/// Everything as it was on an earlier day.
struct PhoneBackups: View {
  @Environment(Store.self) private var store
  @State private var picked: URL?
  var body: some View {
    List {
      Section {
        ForEach(store.backups, id: \.self) { url in
          HStack {
            Button(url.deletingPathExtension().lastPathComponent) { picked = url }
              .foregroundStyle(.white)
            Spacer(minLength: 4)
            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
              .accessibilityLabel("Share backup")
          }.buttonStyle(.borderless)
        }
        if store.backups.isEmpty { Text("No backups yet").foregroundStyle(KP.secondary) }
      } footer: {
        Text("KronPal makes one every day and before each import, and keeps the last 30 days.")
      }
    }.navigationTitle("Backups")
      .alert(
        "Replace everything in KronPal?",
        isPresented: Binding { picked != nil } set: { if !$0 { picked = nil } }, presenting: picked
      ) { url in
        Button("Restore", role: .destructive) {
          do { try store.importFile(url) } catch { store.errorMessage = error.localizedDescription }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          "Your plan goes back to “\($0.deletingPathExtension().lastPathComponent)”, also on a "
            + "paired Apple Watch. What is here now is backed up first.")
      }
  }
}

struct PhoneDeletions: View {
  @Environment(Store.self) private var store
  @State private var deletions: [Database.Deletion] = []
  var body: some View {
    List {
      Section {
        ForEach(deletions) { item in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title.isEmpty ? "Untitled" : item.title).lineLimit(1)
              Text(
                item.date.formatted(date: .abbreviated, time: .shortened)
                  + (item.count > 1 ? ", with \(item.count - 1) more" : "")
              ).font(.footnote).foregroundStyle(KP.secondary)
            }
            Spacer(minLength: 4)
            Button("Restore") {
              do { try store.restore(item) } catch { store.errorMessage = error.localizedDescription }
              load()
            }.accessibilityLabel("Restore " + item.title)
          }
        }
        if deletions.isEmpty { Text("Nothing was deleted lately").foregroundStyle(KP.secondary) }
      } footer: {
        Text("Deleted for good after 30 days.")
      }
    }.navigationTitle("Recently deleted").onAppear(perform: load)
  }
  private func load() { deletions = (try? store.database?.deletions()) ?? [] }
}

/// Projects and groups that were put away.
struct PhoneArchive: View {
  @Environment(Store.self) private var store
  var body: some View {
    List {
      if !store.archivedProjects.isEmpty {
        Section("Projects") {
          ForEach(store.archivedProjects) { project in
            row(project.name, project.color, project.archived, project.id)
          }
        }
      }
      let projects = store.data.projects.filter { project in
        project.archived == nil && project.groups.contains { $0.archived != nil }
      }
      ForEach(projects) { project in
        Section("Groups in " + project.name) {
          ForEach(project.groups.filter { $0.archived != nil }) { group in
            row(group.name, project.color, group.archived, group.id)
          }
        }
      }
      if store.archivedProjects.isEmpty, projects.isEmpty {
        Text("Nothing is archived").foregroundStyle(KP.secondary)
      }
    }.navigationTitle("Archive").navigationBarTitleDisplayMode(.inline)
  }
  private func row(_ name: String, _ color: Hue, _ date: Date?, _ id: UUID) -> some View {
    HStack(spacing: 14) {
      Circle().fill(color.ink).frame(width: 12, height: 12)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).lineLimit(1)
        if let date {
          Text("Archived on " + date.formatted(date: .long, time: .omitted)).font(.footnote)
            .foregroundStyle(KP.secondary)
        }
      }
      Spacer(minLength: 4)
      Button("Restore") { store.unarchive(id) }.accessibilityLabel("Restore " + name)
    }
  }
}
