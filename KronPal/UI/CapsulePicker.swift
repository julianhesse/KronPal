import SwiftUI

/// A few choices next to each other, with the picked one on a capsule that glides along.
struct CapsulePicker<Choice: Hashable & RawRepresentable<String>>: View {
  let choices: [Choice]
  let selection: Choice
  /// Of each choice. Without one, they fill the space.
  var width: CGFloat?
  let pick: (Choice) -> Void
  @Namespace private var space
  var body: some View {
    HStack(spacing: 0) {
      ForEach(choices, id: \.self) { choice in
        let isPicked = choice == selection
        Button {
          pick(choice)
        } label: {
          Text(choice.rawValue).frame(minWidth: width, maxWidth: width ?? .infinity)
            .frame(height: 26).foregroundStyle(isPicked ? .white : KP.secondary)
            .background {
              if isPicked {
                Capsule().fill(KP.control).matchedGeometryEffect(id: "picked", in: space)
              }
            }.contentShape(Capsule())
        }.accessibilityAddTraits(isPicked ? .isSelected : [])
      }
    }.animation(KP.motion(.snappy(duration: 0.25)), value: selection)
      .padding(3).background(KP.raised, in: Capsule()).buttonStyle(.plain)
      .font(.system(size: 13, weight: .medium))
  }
}
