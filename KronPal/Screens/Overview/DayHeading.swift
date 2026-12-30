import SwiftUI

/// An event without a time, above the hours.
private struct AllDayLabel: View {
  @Environment(Store.self) var store
  let event: Appointment

  var body: some View {
    let hue = store.color(event)
    let label = AgendaItem.event(event).label
    // Time for travel and rest is only outlined.
    let isBuffer = event.kind != .event
    HStack(alignment: .top, spacing: 5) {
      if !isBuffer { Capsule().fill(hue.ink).frame(width: 3) }
      Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1)
    }.padding(.horizontal, 7).padding(.vertical, 6.5)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .foregroundStyle(isBuffer ? KP.secondary : hue.ink)
      .background(isBuffer ? .clear : hue.tint, in: RoundedRectangle(cornerRadius: 7))
      .overlay {
        if isBuffer {
          RoundedRectangle(cornerRadius: 7).strokeBorder(
            KP.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
      }.clipped().frame(height: 28).help(label)
  }
}

struct DayHeading: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let date: Date
  let rowHeight: CGFloat

  var body: some View {
    VStack(spacing: 0) {
      heading.frame(height: 60)
      ScrollView {
        VStack(spacing: 2) {
          ForEach(store.agenda(on: date).filter(\.allDay)) { item in
            if case .event(let event) = item {
              if store.canEdit(event) {
                let place = TaskEditor.Anchor.block(event.id, date)
                Button {
                  editor.open(EventDraft(event), at: place, in: store)
                } label: {
                  AllDayLabel(event: event).contentShape(Rectangle())
                }.buttonStyle(.plain).taskPopover(place)
              } else {
                EventButton(event: event) { AllDayLabel(event: event) }
              }
            }
          }
        }.padding(.horizontal, 3)
      }.scrollBounceBehavior(.basedOnSize).frame(height: rowHeight)
    }.background(
      date == store.today ? KP.surface : KP.canvas,
      in: UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
  }
  private var heading: some View {
    let minutes = store.capacity(on: date).minutes
    let amount = minutes == 0 ? "Free" : String(format: "%dh %02dm", minutes / 60, minutes % 60)
    let name = date.formatted(
      .dateTime.locale(Locale(identifier: "en_GB")).weekday(.abbreviated).day())
    return GeometryReader { g in
      VStack(spacing: 7) {
        HStack(spacing: 2) {
          Text(name).font(.system(size: 14, weight: date == store.today ? .bold : .medium))
          Spacer(minLength: 0)
          if g.size.width >= 98 {
            Text(amount).font(.system(size: 11)).foregroundStyle(KP.secondary)
          }
        }.lineLimit(1).minimumScaleFactor(0.75)
        LoadBar(date: date)
      }.padding(.horizontal, g.size.width < 98 ? 5 : 10).padding(.top, 14)
    }
  }
}

struct EventButton<Label: View>: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let event: Appointment
  @ViewBuilder let label: Label
  @State private var open = false
  var body: some View {
    Button {
      editor.deselect()
      open = true
    } label: {
      label.contentShape(Rectangle())
    }.buttonStyle(.plain).popover(
      isPresented: Binding(
        get: { open },
        set: {
          open = $0
          if !$0 { editor.noteClosed() }
        }), arrowEdge: .trailing
    ) {
      EventPopover(event: event).environment(store)
    }
  }
}
