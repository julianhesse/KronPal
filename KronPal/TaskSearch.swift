import Foundation

/// What was typed into a search field. All words have to occur somewhere, in any order. A word with
/// `#` in front only looks at tags. Upper and lower case and accents do not matter.
nonisolated struct SearchWords {
  private let words: [[UInt8]]
  private let tags: [String]
  init(_ text: String) {
    let all = text.split(whereSeparator: \.isWhitespace).map(String.init)
    words = all.filter { !$0.hasPrefix("#") }.map(SearchText.fold).filter { !$0.isEmpty }
    // The "#" alone is a tag that is about to be typed.
    tags = all.filter { $0.hasPrefix("#") }.map { Tag.key(String($0.dropFirst())) }
      .filter { !$0.isEmpty }
  }
  var isEmpty: Bool { words.isEmpty && tags.isEmpty }

  func match(_ text: SearchText, project: [UInt8] = []) -> Bool {
    tags.allSatisfy { tag in text.tags.contains { $0.hasPrefix(tag) } }
      && words.allSatisfy { SearchText.contains($0, in: text.all) || SearchText.contains($0, in: project) }
  }
  /// Whether the title alone is enough, which makes it a better result.
  func isInTitle(_ text: SearchText) -> Bool {
    words.allSatisfy { SearchText.contains($0, in: text.title) }
  }
}

/// The text of a task, prepared so that looking through thousands of them takes no time.
nonisolated struct SearchText {
  let title: [UInt8]
  /// Title, notes and tags. Words have no line breaks, so none is found across two of them.
  let all: [UInt8]
  /// In the form in which tags are compared.
  let tags: [String]
  init(_ task: WorkItem) {
    title = Self.fold(task.title)
    all = title + [10] + Self.fold(task.notes) + [10] + Self.fold(task.tags.joined(separator: "\n"))
    tags = task.tags.map(Tag.key)
  }
  static func fold(_ text: String) -> [UInt8] {
    Array(
      text.folding(
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
  }
  static func contains(_ word: [UInt8], in text: [UInt8]) -> Bool {
    text.withUnsafeBytes { text in
      word.withUnsafeBytes { word in
        guard let start = text.baseAddress, let first = word.baseAddress else { return word.isEmpty }
        return memmem(start, text.count, first, word.count) != nil
      }
    }
  }
}
/// Prepares each task once, and again only after its text changed.
final class SearchIndex {
  private var known: [UUID: (title: String, notes: String, tags: [String], text: SearchText)] = [:]
  func text(of task: WorkItem) -> SearchText {
    if let old = known[task.id], old.title == task.title, old.notes == task.notes,
      old.tags == task.tags
    {
      return old.text
    }
    let text = SearchText(task)
    known[task.id] = (task.title, task.notes, task.tags, text)
    return text
  }
  /// Text of deleted tasks must not stay around.
  func keep(_ tasks: [WorkItem]) {
    guard known.count > tasks.count else { return }
    let ids = Set(tasks.map(\.id))
    known = known.filter { ids.contains($0.key) }
  }
}

/// Looks through the tasks of all projects and the inbox.
struct TaskSearch: Equatable {
  var text = ""
  var tag: String?
  var isEmpty: Bool { tag == nil && SearchWords(text).isEmpty }
}

extension Store {
  /// The best results first: found by title, then important ones, then the newest. In any other
  /// order the newest come first, to be sorted from there. Archived tasks are left out.
  func found(_ search: TaskSearch, by order: TaskOrder = .match) -> [WorkItem] {
    guard !search.isEmpty else { return [] }
    let words = SearchWords(search.text)
    let key = search.tag.map(Tag.key)
    let names = Dictionary(
      data.projects.map { ($0.id, SearchText.fold($0.name)) }, uniquingKeysWith: { first, _ in first })
    let inbox = SearchText.fold("Inbox")
    let archive = data.archive
    searchIndex.keep(data.tasks)
    return data.tasks.enumerated().compactMap { index, task -> (task: WorkItem, index: Int, rank: Int)? in
      guard task.id != draftID, !archive.contains(task) else { return nil }
      let text = searchIndex.text(of: task)
      guard key == nil || text.tags.contains(where: { $0 == key }),
        words.match(text, project: task.projectID.map { names[$0] ?? [] } ?? inbox)
      else { return nil }
      guard order == .match else { return (task, index, 0) }
      // Not by when they were touched, or ticking one off would move it away under the pointer.
      return (task, index, (words.isInTitle(text) ? 0 : 2) + (task.important ? 0 : 1))
    }.sorted { ($0.rank, $1.index) < ($1.rank, $0.index) }.map(\.task)
  }
  func finds(_ words: SearchWords, in task: WorkItem) -> Bool {
    words.match(searchIndex.text(of: task))
  }
  func show(tag: String) {
    search = TaskSearch(tag: tag)
    screen = .search
  }
  /// Where a found task is, as its title alone does not say it.
  func place(_ task: WorkItem) -> String {
    let name = project(task.projectID)?.name ?? "Inbox"
    return self.task(task.parentID).map { name + ", " + $0.title } ?? name
  }
}

extension WorkItem {
  /// Addresses in the notes, each once.
  var links: [URL] { Self.links(in: notes) }
  nonisolated static func links(in text: String) -> [URL] {
    var seen: Set<URL> = []
    return linkRanges(in: text).map(\.url).filter { seen.insert($0).inserted }
  }
  nonisolated private static let linkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue)
  nonisolated static func linkRanges(in text: String) -> [(range: Range<String.Index>, url: URL)] {
    guard !text.isEmpty, let linkDetector else { return [] }
    return linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .compactMap { match in
        // Nothing that opens files or runs something in another app.
        guard let url = match.url, let range = Range(match.range, in: text),
          ["http", "https", "mailto"].contains(url.scheme?.lowercased())
        else { return nil }
        return (range, url)
      }
  }
}
