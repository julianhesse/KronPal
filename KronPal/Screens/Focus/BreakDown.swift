import SwiftUI

/// Adds subtasks to the task in focus, typed or picked from ideas.
struct BreakDown: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  @State private var draft = ""
  @State private var ideas = StepIdeas()
  @FocusState private var typing: Bool

  var body: some View {
    let hue = store.color(task)
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 10) {
        Image(systemName: "plus").foregroundStyle(KP.secondary)
        TextField(
          "Add subtask", text: $draft,
          prompt: Text("Add a subtask").foregroundStyle(KP.secondary)
        ).textFieldStyle(.plain).focused($typing)
          .onSubmit {
            add()
            typing = true
          }
          #if os(macOS)
            .onExitCommand {
              add()
              typing = false
            }
          #endif
        if StepIdeas.isPossible {
          Button {
            ideas.load(for: task, in: store)
          } label: {
            HStack(spacing: 5) {
              if ideas.loading {
                ProgressView().controlSize(.mini)
              } else {
                Image(systemName: "sparkles")
              }
              Text(ideas.ideas.isEmpty ? "Suggest" : "More")
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 24)
              .background(KP.raised, in: Capsule()).contentShape(Capsule())
          }.buttonStyle(PressStyle()).disabled(ideas.loading)
            .help("Get ideas for subtasks from Apple Intelligence on this Mac")
        }
      }.padding(.leading, 11).padding(.trailing, 5).frame(height: 34)
        .overlay {
          RoundedRectangle(cornerRadius: 10).strokeBorder(typing ? KP.focus : KP.control)
        }
      ForEach(ideas.ideas, id: \.self) { idea in
        Button {
          withAnimation(KP.motion(.smooth(duration: 0.25))) {
            ideas.remove(idea)
            store.addStep(idea, to: task)
          }
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "plus.circle").font(.system(size: 16))
            Text(idea).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
          }.padding(.horizontal, 11).padding(.vertical, 7).frame(minHeight: 32)
            .foregroundStyle(hue.ink)
            .overlay {
              RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                  hue.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }.contentShape(Rectangle())
        }.buttonStyle(PressStyle()).help("Add this subtask")
      }
      if !ideas.ideas.isEmpty {
        HStack(spacing: 14) {
          Button("Add all") {
            let all = ideas.ideas
            withAnimation(KP.motion(.smooth(duration: 0.25))) {
              ideas.clear()
              store.addSteps(all, to: task)
            }
          }.foregroundStyle(KP.focus)
          Button("Dismiss") { ideas.clear() }.foregroundStyle(KP.secondary)
        }.buttonStyle(.plain).padding(.leading, 11).padding(.top, 2)
      }
      if let message = ideas.message {
        Text(message).font(.system(size: 12)).foregroundStyle(KP.secondary).padding(.leading, 11)
      }
    }.font(.system(size: 13)).onDisappear { ideas.clear() }
  }
  /// Adds what was typed, if anything.
  private func add() {
    withAnimation(KP.motion(.smooth(duration: 0.25))) { store.addStep(draft, to: task) }
    draft = ""
  }
}
