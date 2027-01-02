import Foundation

#if os(macOS)
  import AppKit

  /// SQLite protects individual writes, but each copy keeps its own journal in memory.
  enum LaunchLock {
    case acquired(FileHandle)
    case busy(pid_t?)
    case unavailable

    // Keep the file open until the process exits, even while the app is quitting.
    private static var held: FileHandle?

    static func protect(_ folder: URL) -> Bool {
      switch acquire(folder, wait: .seconds(2)) {
      case .acquired(let file):
        held = file
        return true
      case .unavailable: return false
      case .busy(let pid):
        if let pid, pid > 0, let app = NSRunningApplication(processIdentifier: pid),
          let id = Bundle.main.bundleIdentifier, app.bundleIdentifier == id
        {
          app.activate(options: .activateAllWindows)
        }
        exit(0)
      }
    }

    static func acquire(_ folder: URL, wait: Duration = .zero) -> LaunchLock {
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let path = folder.appending(path: ".kronpal.lock").path
      let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
      guard fd >= 0 else { return .unavailable }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      let deadline = ContinuousClock.now + wait
      while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK else { return .unavailable }
        // A previous copy may still be finishing a save during a quick relaunch.
        if ContinuousClock.now >= deadline {
          let data = try? file.read(upToCount: 32)
          return .busy(data.flatMap { pid_t(String(decoding: $0, as: UTF8.self)) })
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      }
      // Never truncate another file linked here.
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
      else { return .unavailable }
      // Replacing or removing the file would let another copy lock a different file.
      try? file.truncate(atOffset: 0)
      try? file.write(contentsOf: Data(String(getpid()).utf8))
      return .acquired(file)
    }
  }
#endif

extension Store {
  static func launch(_ args: [String] = CommandLine.arguments) -> Store {
    func value(_ key: String) -> String? {
      guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
      return args[i + 1]
    }
    let store: Store
    if args.contains("--demo") || args.contains("--demo-over-limit") {
      store = demoWithCalendar(over: args.contains("--demo-over-limit"))
      #if !os(macOS)
        // The Mac app loads events at launch anyway.
        Task { [store] in await store.refreshConnection() }
      #endif
    } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || NSClassFromString("XCTestCase") != nil
    {
      store = Store(service: FakeCalendarService())
    } else {
      let dir =
        value("--data-dir").map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "KronPal")
      #if os(macOS)
        let locked = LaunchLock.protect(dir)
        let service = AppleCalendarService()
      #else
        let locked = true
        #if os(iOS)
          let service = AppleCalendarService()
        #else
          // Apple Watch gets the events from the iPhone.
          let service = FakeCalendarService()
        #endif
      #endif
      store = Store(
        file: dir.appending(path: "kronpal.sqlite"), legacy: dir.appending(path: "journal.json"),
        locked: locked, service: service)
      #if os(macOS)
        store.openFolder.start(store)
      #endif
    }
    if value("--screen") == "focus" { store.screen = .focus }
    if value("--screen") == "inbox" { store.screen = .inbox }
    if value("--screen") == "search" {
      store.screen = .search
      if let tag = value("--tag") { store.show(tag: tag) }
    }
    if value("--screen") == "project", let p = store.data.projects.first {
      store.screen = .project(p.id)
    }
    return store
  }
}
