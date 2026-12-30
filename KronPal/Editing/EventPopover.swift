import SwiftUI

/// An event that cannot be changed here, because it has guests or its calendar is read-only.
struct EventPopover: View {
  @Environment(Store.self) var store
  let event: Appointment
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Capsule().fill(store.color(event).ink).frame(width: 4)
        Text(event.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
          .padding(.vertical, 10)
        Spacer(minLength: 0)
      }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      VStack(alignment: .leading, spacing: 6) {
        Text(event.start.formatted(date: .long, time: .omitted))
        Text(
          event.allDay ? "All day" : KP.time(event.start) + " – " + KP.time(event.end))
        if event.isFree, !event.allDay {
          Text("Marked as free, so its time can be planned").foregroundStyle(.secondary)
        }
        if !event.allDay, store.leaveTime(event) < event.start {
          Text("Leave at " + KP.time(store.leaveTime(event))).foregroundStyle(KP.focus)
        }
        if let repeats = event.details?.repeats { Text(repeats.name).foregroundStyle(.secondary) }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
        .modifier(PopoverCard())
      if let call = event.call { CallButton(url: call) }
      if event.details?.location != nil || event.details?.notes != nil {
        VStack(alignment: .leading, spacing: 6) {
          if let location = event.details?.location { Text(location).lineLimit(3) }
          if let notes = event.details?.notes {
            Text(notes).foregroundStyle(.secondary).lineLimit(8)
          }
        }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, 10).modifier(PopoverCard())
      }
      if event.externalID != nil {
        Text(
          "From \(store.source(event.calendarID).map { "“\($0.title)” in " } ?? "")Apple Calendar. "
            + (event.details?.hasGuests == true
              ? "It has guests, so change it or reply there." : "It cannot be changed here.")
        )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
          Button("Open Apple Calendar") {
            guard
              let app = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: "com.apple.iCal")
            else { return }
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
          }
        #endif
      }
    }.font(.system(size: 13)).padding(14).frame(width: 300)
  }
}
