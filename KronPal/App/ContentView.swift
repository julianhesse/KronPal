import SwiftUI

struct ContentView: View {
  @Environment(Store.self) private var store
  #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
  #endif
  var body: some View {
    HStack(spacing: 0) {
      Sidebar()
      Group {
        switch store.screen {
        case .overview: OverviewScreen()
        case .inbox: InboxScreen()
        case .search: SearchScreen()
        case .focus: FocusScreen()
        case .project(let id): ProjectScreen(projectID: id)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        // The days on screen are midnights of the time zone.
        .id(store.calendar.timeZone)
    }.foregroundStyle(.white).background(.black).ignoresSafeArea()
      .frame(minWidth: 1080, minHeight: 680)
      .overlay(alignment: .bottom) {
        // The stack stays, so that what it holds can move in and out.
        ZStack {
          if store.screen != .focus, store.lastCompleted != nil, let next = store.next {
            HStack(spacing: 14) {
              let today = store.calendar.isDate(next.start, inSameDayAs: store.today)
              let when =
                today ? " at " + KP.time(next.start) : " · " + store.sessionLabel(next.start)
              switch next {
              case .task(let task):
                Text("Next: " + task.title + when)
                PillButton(title: "Start", fill: KP.focus, ink: .black) { store.focus(on: task) }
              case .block(let block, let name):
                Text("Next: " + name + when)
                PillButton(title: "Start", fill: KP.focus, ink: .black) { store.focus(on: block) }
              case .event(let event):
                Text("Next: " + event.title + when)
                if store.leaveTime(event) < event.start {
                  Text("Leave at " + KP.time(store.leaveTime(event))).foregroundStyle(KP.focus)
                }
              }
              Button {
                store.lastCompleted = nil
              } label: {
                Image(systemName: "xmark")
              }.buttonStyle(.plain).help("Dismiss")
            }.padding(14).background(KP.raised, in: RoundedRectangle(cornerRadius: 14)).padding(20)
              .transition(
                KP.motion(.default) == nil
                  ? .opacity : .move(edge: .bottom).combined(with: .opacity))
          }
        }.animation(
          .spring(duration: 0.4, bounce: 0.25),
          value: store.screen != .focus && store.lastCompleted != nil && store.next != nil)
      }
      .alert(
        "Were you still working?",
        isPresented: Binding(get: { store.awaySince != nil }, set: { _ in }),
        presenting: store.awaySince
      ) { start in
        Button("Yes, count \(KP.duration(Int(store.now.timeIntervalSince(start) / 60)))") {
          store.resolveAway(worked: true)
        }
        Button("No, leave it out", role: .cancel) { store.resolveAway(worked: false) }
      } message: { _ in
        Text(store.awayMessage)
      }
      .modifier(EventQuestion())
      .overlay { CelebrationOverlay() }
      .overlay(alignment: .top) {
        VStack(spacing: 10) {
          AlarmBanner()
          errorBanner
          unsavedBanner
          ForEach(SyncKind.allCases, id: \.self) { accessBanner($0) }
        }.padding(20)
          .animation(KP.motion(.spring(duration: 0.4, bounce: 0.2)), value: store.alarm)
      }
      #if os(macOS)
        .onAppear { FocusPip.shared.openMain = { openWindow(id: "main") } }
      #endif
  }
  @ViewBuilder private var errorBanner: some View {
    let failed = SyncKind.allCases.first { store.syncErrors[$0] != nil }
    if let message = store.storageError ?? store.errorMessage
      ?? failed.flatMap({ store.syncErrors[$0] })
    {
      HStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(KP.warning)
        Text(message).lineLimit(3)
        #if os(macOS)
          if store.storageError != nil {
            Button("Data Settings…") {
              store.settingsTab = "Data"
              openSettings()
            }
          }
        #endif
        if store.storageError == nil {
          closeButton {
            if store.errorMessage != nil {
              store.errorMessage = nil
            } else if let failed {
              store.syncErrors[failed] = nil
            }
          }
        }
      }.modifier(WarningBanner())
    }
  }
  /// One at a time, as there can be several.
  @ViewBuilder private var unsavedBanner: some View {
    if let unsaved = store.unsavedEvents.first {
      HStack(spacing: 12) {
        Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(KP.warning)
        Text("Your changes to “\(unsaved.title)” are not saved yet.").lineLimit(3)
        Button("Open again") {
          store.screen = .overview
          store.reopenedEvent = unsaved.id
        }
        Button("Discard") { store.dropUnsaved(unsaved.id) }
      }.modifier(WarningBanner())
    }
  }
  @ViewBuilder private func accessBanner(_ kind: SyncKind) -> some View {
    if store.noAccess.contains(kind), !store.toldNoAccess.contains(kind) {
      HStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(KP.warning)
        Text(kind.noAccessText).lineLimit(3)
        #if os(macOS)
          AccessButton(kind: kind)
        #endif
        closeButton { store.toldNoAccess.insert(kind) }
      }.modifier(WarningBanner())
    }
  }
  private func closeButton(_ close: @escaping () -> Void) -> some View {
    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).help("Dismiss")
  }
}
private struct WarningBanner: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.system(size: 13)).padding(14)
      .background(KP.warningTint, in: RoundedRectangle(cornerRadius: 14)).frame(maxWidth: 600)
  }
}
extension Store {
  var awayMessage: String {
    guard let start = awaySince, let current else { return "" }
    let day =
      calendar.isDate(start, inSameDayAs: today)
      ? "" : start.formatted(.dateTime.weekday(.wide)) + ", "
    return "KronPal was closed or your Mac was asleep since \(day)\(KP.time(start)), while "
      + "“\(current.title)” was running. The time before that is saved."
  }
}
