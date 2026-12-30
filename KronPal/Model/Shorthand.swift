import Foundation

nonisolated extension Date {
  func adding(minutes: Int) -> Date { addingTimeInterval(Double(minutes) * 60) }
}
nonisolated extension Dictionary {
  /// Of several values for a key, the first one stays.
  init(firstWins pairs: some Sequence<(Key, Value)>) {
    self.init(pairs, uniquingKeysWith: { first, _ in first })
  }
}
