import Foundation

@testable import KronPal

extension Store {
  func rename(_ item: WorkItem, _ title: String) {
    undoable("Rename") { update(item.id) { $0.title = title } }
  }
}
