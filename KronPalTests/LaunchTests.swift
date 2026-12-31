import XCTest

@testable import KronPal

@MainActor final class LaunchTests: XCTestCase {
  private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  func testOnlyOneCopyCanHoldTheFolderUntilItCloses() throws {
    guard case .acquired(let first) = LaunchLock.acquire(folder) else { return XCTFail() }
    let flags = fcntl(first.fileDescriptor, F_GETFD)
    XCTAssertNotEqual(flags, -1)
    XCTAssertEqual(flags & FD_CLOEXEC, FD_CLOEXEC)
    guard case .busy(let pid) = LaunchLock.acquire(folder) else { return XCTFail() }
    XCTAssertEqual(pid, getpid())
    let other = folder.appending(path: "other")
    guard case .acquired(let second) = LaunchLock.acquire(other) else { return XCTFail() }
    try second.close()
    try first.truncate(atOffset: 0)
    guard case .busy(nil) = LaunchLock.acquire(folder) else { return XCTFail() }
    try first.close()
    guard case .acquired(let next) = LaunchLock.acquire(folder) else { return XCTFail() }
    try next.close()
  }

  func testRelaunchCanWaitForThePreviousCopyToQuit() throws {
    guard case .acquired(let first) = LaunchLock.acquire(folder) else { return XCTFail() }
    RunLoop.main.perform { try? first.close() }
    guard case .acquired(let next) = LaunchLock.acquire(folder, wait: .seconds(1)) else {
      return XCTFail()
    }
    try next.close()
  }

  func testUnavailableLockDisablesOpeningAndRestoring() throws {
    let files = FileManager.default
    let lock = folder.appending(path: ".kronpal.lock")
    try files.createDirectory(at: lock, withIntermediateDirectories: true)
    let file = folder.appending(path: "kronpal.sqlite")
    let store = Store(file: file, locked: LaunchLock.protect(folder), service: FakeCalendarService())
    XCTAssertFalse(store.isSaved)
    XCTAssertTrue(try XCTUnwrap(store.storageError).contains("file locking"))
    store.addTask("Only in memory")
    XCTAssertFalse(store.quit())
    let backup = folder.appending(path: "copy.json")
    try store.exportJSON(to: backup)
    XCTAssertThrowsError(try store.recover(from: backup))
    XCTAssertFalse(files.fileExists(atPath: file.path))
  }

  func testProblemReportOnlyNamesTheVersions() {
    let system = OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0)
    XCTAssertEqual(
      ProjectPage.newIssue(app: "1.0", system: system).absoluteString,
      ProjectPage.home.absoluteString + "/issues/new?body=%0A%0AKronPal%201.0%0AmacOS%2027.1.0")
  }

  func testInvalidFolderDoesNotCountAsAnotherCopy() throws {
    try Data().write(to: folder)
    guard case .unavailable = LaunchLock.acquire(folder) else { return XCTFail() }
  }
}
