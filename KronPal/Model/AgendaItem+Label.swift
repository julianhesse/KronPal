import Foundation

extension AgendaItem {
  var allDay: Bool {
    if case .event(let event) = self { return event.allDay }
    return false
  }
  var isBlock: Bool { if case .block = self { true } else { false } }
  var label: String {
    switch self {
    case .task(let t): t.title
    case .event(let e): e.title
    case .block(_, let name): name
    }
  }
}
