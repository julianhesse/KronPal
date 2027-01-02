import SwiftUI

struct Swatch: View {
  static let size: CGFloat = 20
  let color: Color
  let selected: Bool
  let name: String
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      Circle().fill(color).frame(width: Self.size, height: Self.size).overlay {
        if selected {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            .foregroundStyle(.black)
        }
      }.contentShape(Circle())
    }.buttonStyle(.plain).help(name).accessibilityLabel(name)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// All colors at a glance, plus a custom one.
struct ColorPalette: View {
  static let columns = 13, gap: CGFloat = 8
  static let width = CGFloat(columns) * (Swatch.size + gap) - gap
  /// Nil when nothing here is chosen.
  let selection: Hue?
  /// Where a custom color starts when nothing is chosen.
  var fallback = Hue.blue
  let pick: (Hue) -> Void
  @State private var customizing = false

  var body: some View {
    let custom = selection?.isCustom == true
    VStack(alignment: .leading, spacing: 12) {
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: Swatch.size, maximum: Swatch.size), spacing: Self.gap)],
        alignment: .leading, spacing: Self.gap
      ) {
        ForEach(Hue.palette, id: \.hue) { hue, _ in
          Swatch(color: hue.ink, selected: selection == hue, name: hue.rawValue.capitalized) {
            pick(hue)
          }
        }
      }
      Button {
        customizing.toggle()
      } label: {
        HStack(spacing: 8) {
          Circle().fill(custom ? selection!.ink : KP.control)
            .frame(width: Swatch.size, height: Swatch.size).overlay {
              Image(systemName: custom ? "checkmark" : "pencil")
                .font(.system(size: 10, weight: .bold)).foregroundStyle(custom ? .black : .white)
            }
          Text("Custom color")
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(KP.secondary).rotationEffect(.degrees(customizing ? 90 : 0))
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(custom ? .isSelected : [])
        .accessibilityValue(customizing ? "Expanded" : "Collapsed")
      if customizing { CustomColor(current: selection ?? fallback, pick: pick) }
    }.frame(maxWidth: Self.width, alignment: .leading)
  }
}

/// Built in rather than the system color panel, which is a separate window and closes popovers.
private struct CustomColor: View {
  let current: Hue
  let pick: (Hue) -> Void
  @State private var color: HSB
  @State private var hex: String

  init(current: Hue, pick: @escaping (Hue) -> Void) {
    self.current = current
    self.pick = pick
    _color = State(initialValue: HSB(rgb: current.rgb))
    _hex = State(initialValue: Hue(rgb: current.rgb).rawValue)
  }

  var body: some View {
    let tone = Hue(rgb: color.rgb).tone
    VStack(alignment: .leading, spacing: 12) {
      ColorField(x: color.s, y: 1 - color.b, thumb: KP.rgb(color.rgb)) {
        Color(hue: color.h, saturation: 1, brightness: 1)
        LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
        LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
      } move: { x, y in
        show(HSB(h: color.h, s: x, b: 1 - y))
      } done: {
        commit()
      }.frame(height: 120)
      ColorField(
        x: color.h, y: 0.5, thumb: Color(hue: color.h, saturation: 1, brightness: 1)
      ) {
        LinearGradient(
          colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) },
          startPoint: .leading, endPoint: .trailing)
      } move: { x, _ in
        show(HSB(h: x, s: color.s, b: color.b))
      } done: {
        commit()
      }.frame(height: 16)
      HStack(spacing: 12) {
        TextField("Hex", text: Binding(get: { hex }, set: type)).labelsHidden()
          .textFieldStyle(.roundedBorder).monospaced().frame(width: 90)
          .accessibilityLabel("Hex color")
        // Dark colors are lightened to stay readable, so show the result.
        Text("Preview").font(.system(size: 12, weight: .medium)).foregroundStyle(tone.ink)
          .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
          .background(tone.tint, in: RoundedRectangle(cornerRadius: 7))
          .help("Dark colors are lightened to stay readable")
      }
    }.onChange(of: current) {
      if current.rgb != color.rgb { show(HSB(rgb: current.rgb)) }
    }
  }
  private func show(_ new: HSB) {
    color = new
    hex = Hue(rgb: new.rgb).rawValue
  }
  private func commit() { pick(Hue(rgb: color.rgb)) }
  private func type(_ text: String) {
    guard text != hex else { return }
    hex = text
    guard let rgb = Hue.parse(text), rgb != color.rgb else { return }
    color = HSB(rgb: rgb)
    commit()
  }
}

/// A gradient with a thumb to drag. Positions run from 0 to 1. The hex field is the accessible way.
private struct ColorField<Background: View>: View {
  let x: Double, y: Double
  let thumb: Color
  @ViewBuilder let background: Background
  let move: (Double, Double) -> Void
  let done: () -> Void

  var body: some View {
    GeometryReader { g in
      ZStack { background }.clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
          Circle().fill(thumb).strokeBorder(.white, lineWidth: 2).frame(width: 16, height: 16)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .position(
              x: min(max(8, x * g.size.width), g.size.width - 8),
              y: min(max(8, y * g.size.height), g.size.height - 8))
        }.contentShape(Rectangle()).gesture(
          DragGesture(minimumDistance: 0).onChanged {
            move(
              min(1, max(0, $0.location.x / g.size.width)),
              min(1, max(0, $0.location.y / g.size.height)))
          }.onEnded { _ in done() })
    }.accessibilityHidden(true)
  }
}
