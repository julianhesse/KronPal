import FoundationModels
import NaturalLanguage
import SwiftUI

/// Ideas for how to break down a task. Apple's model runs on this Mac, so nothing is sent anywhere.
@Observable final class StepIdeas {
  private(set) var ideas: [String] = []
  private(set) var loading = false
  private(set) var message: String?
  @ObservationIgnored private var work: Task<Void, Never>?

  /// False on devices that can never run the model.
  static var isPossible: Bool {
    SystemLanguageModel.default.availability != .unavailable(.deviceNotEligible)
  }

  func clear() {
    work?.cancel()
    work = nil
    ideas = []
    loading = false
    message = nil
  }
  func remove(_ idea: String) { ideas.removeAll { $0 == idea } }

  func load(for task: WorkItem, in store: Store) {
    clear()
    switch SystemLanguageModel.default.availability {
    case .available: break
    case .unavailable(.appleIntelligenceNotEnabled):
      message = "Turn on Apple Intelligence in System Settings to get ideas."
      return
    case .unavailable(.modelNotReady):
      message = "Apple Intelligence is still getting ready. Try again later."
      return
    default:
      message = "Ideas are not available on this Mac."
      return
    }
    loading = true
    let steps = store.children(task.id).map(\.title)
    let prompt = Self.prompt(task, project: store.project(task.projectID)?.name, steps: steps)
    work = Task { [weak self] in
      do {
        let session = LanguageModelSession(instructions: Self.rules)
        let answer = try await session.respond(to: prompt, generating: Breakdown.self)
        guard !Task.isCancelled, let self else { return }
        ideas = Self.cleaned(answer.content.steps, known: steps + [task.title])
        message = ideas.isEmpty ? "No new ideas for this task." : nil
        loading = false
      } catch {
        guard !Task.isCancelled, let self else { return }
        message = "Could not find ideas for this task."
        loading = false
      }
    }
  }

  static let rules = """
    You break a task from a planner into small steps, so it is easy to get going.
    The first step is tiny and can be done right away, in under five minutes.
    Each step is one concrete action that starts with a verb, at most eight words, no numbering.
    Only use what the task says. Do not invent names, dates or facts.
    """
  static func prompt(_ task: WorkItem, project: String?, steps: [String]) -> String {
    var lines = ["Task: " + task.title]
    if let project { lines.append("Project: " + project) }
    lines.append("Planned time: \(task.estimate) minutes")
    if !steps.isEmpty {
      lines.append(
        "These steps exist already, do not repeat them: " + steps.joined(separator: "; "))
    }
    // Left to itself, the model often answers German tasks in English.
    let recognizer = NLLanguageRecognizer()
    recognizer.languageConstraints = SystemLanguageModel.default.supportedLanguages
      .compactMap(\.languageCode).map { NLLanguage($0.identifier) }
    recognizer.processString(([task.title] + steps).joined(separator: ". "))
    if let language = recognizer.dominantLanguage,
      let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue)
    {
      lines.append("Write the steps in " + name + ".")
    }
    return lines.joined(separator: "\n")
  }
  /// Without empty ones and ones that are there already.
  static func cleaned(_ ideas: [String], known: [String]) -> [String] {
    var seen = Set(known.map { $0.lowercased() })
    return ideas.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
  }
}

@Generable nonisolated struct Breakdown {
  @Guide(description: "The steps in the order they are done", .count(3...5))
  var steps: [String]
}
