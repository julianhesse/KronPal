import XCTest

extension XCTestCase {
  /// An empty folder that is deleted after the test. A database gets one of its own, as it keeps
  /// its backups and other files next to it.
  func temporaryFolder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }
}
