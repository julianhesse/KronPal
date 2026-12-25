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
    try first.truncate(atOffset: 0)
    guard case .busy(nil) = LaunchLock.acquire(folder) else { return XCTFail() }
    try first.close()
    guard case .acquired(let next) = LaunchLock.acquire(folder) else { return XCTFail() }
    try next.close()
  }

  func testOtherFoldersAreIndependent() throws {
    guard case .acquired(let first) = LaunchLock.acquire(folder) else { return XCTFail() }
    let other = folder.appending(path: "other")
    guard case .acquired(let second) = LaunchLock.acquire(other) else { return XCTFail() }
    try second.close()
    try first.close()
  }

  func testRelaunchCanWaitForThePreviousCopyToQuit() throws {
    guard case .acquired(let first) = LaunchLock.acquire(folder) else { return XCTFail() }
    RunLoop.main.perform { try? first.close() }
    guard case .acquired(let next) = LaunchLock.acquire(folder, wait: .seconds(1)) else {
      return XCTFail()
    }
    try next.close()
  }

  func testInvalidFolderDoesNotCountAsAnotherCopy() throws {
    try Data().write(to: folder)
    guard case .unavailable = LaunchLock.acquire(folder) else { return XCTFail() }
  }
}
