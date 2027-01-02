import Foundation
import WatchConnectivity

/// Carries changes between iPhone and Apple Watch. `PlanSync` decides what to send.
final class DeviceLink: NSObject {
  private let store: Store
  private var sync: PlanSync!
  private var session: WCSession { .default }
  #if os(iOS)
    /// What another watch was told says nothing about this one.
    private var isNewWatch = false
  #endif

  init(_ store: Store, received: @escaping () -> Void) {
    self.store = store
    super.init()
    #if os(iOS)
      let writesReminders = true
    #else
      let writesReminders = false
    #endif
    sync = PlanSync(store, self, writesReminders: writesReminders, received: received)
    guard store.isSaved, WCSession.isSupported() else { return }
    session.delegate = self
    session.activate()
  }

  func changed() {
    sync.changed()
    introduce()
  }
  /// Says which device this is, and which events there are on the iPhone. Only the latest counts.
  private func introduce() {
    guard isConnected, let device = store.database?.device else { return }
    do {
      var context: [String: Any] = ["device": device]
      let known = session.applicationContext
      #if os(iOS)
        let calendar = try Parcel.encode(store.linkedCalendar)
        if calendar.count < PlanSync.messageLimit {
          sync.share(nil, made: .now)
          guard isNewWatch || known["calendar"] as? Data != calendar else { return }
          context["calendar"] = calendar
          context["made"] = Date()
        } else {
          sync.share(calendar, made: Date())
          guard isNewWatch || known["calendar"] != nil || known["device"] == nil else { return }
        }
      #else
        guard known["device"] as? String != device else { return }
      #endif
      try session.updateApplicationContext(context)
      #if os(iOS)
        isNewWatch = false
      #endif
    } catch { store.errorMessage = error.localizedDescription }
  }
  private func receive(device: String?, calendar: Data?, made: Date?) {
    if let device { sync.heard(from: device) }
    if let calendar, let made { sync.receive(calendar, made: made) }
  }
  /// Came in the background, where the answer goes the same way.
  private func deliver(_ data: Data) {
    guard let answer = sync.receive(data) else { return }
    do { try post(answer, as: .received) } catch { store.errorMessage = error.localizedDescription }
  }
}

extension DeviceLink: ParcelChannel {
  var isConnected: Bool {
    guard store.isSaved, session.activationState == .activated else { return false }
    #if os(iOS)
      return session.isPaired && session.isWatchAppInstalled
    #else
      return session.isCompanionAppInstalled
    #endif
  }
  var isReachable: Bool { session.isReachable }
  func message(_ data: Data, answer: @escaping (Data?) -> Void) {
    session.sendMessageData(data) { reply in
      Task { @MainActor in answer(reply) }
    } errorHandler: { _ in
      Task { @MainActor in answer(nil) }
    }
  }
  func post(_ data: Data, as kind: Parcel.Kind) throws {
    var file: URL?
    if data.count >= PlanSync.messageLimit {
      let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".json")
      try data.write(to: url)
      file = url
    }
    // Answers are about different parcels, so each of them counts.
    if kind != .received {
      infos(kind).forEach { $0.cancel() }
      files(kind).forEach { $0.cancel() }
    }
    if let file {
      session.transferFile(file, metadata: ["kind": kind.rawValue])
    } else {
      session.transferUserInfo(["kind": kind.rawValue, "parcel": data])
    }
  }
  func isWaiting(_ kind: Parcel.Kind) -> Bool { !infos(kind).isEmpty || !files(kind).isEmpty }
  private func infos(_ kind: Parcel.Kind) -> [WCSessionUserInfoTransfer] {
    session.outstandingUserInfoTransfers.filter { $0.userInfo["kind"] as? String == kind.rawValue }
  }
  private func files(_ kind: Parcel.Kind) -> [WCSessionFileTransfer] {
    session.outstandingFileTransfers.filter {
      $0.file.metadata?["kind"] as? String == kind.rawValue
    }
  }
}

extension DeviceLink: WCSessionDelegate {
  nonisolated func session(
    _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
  ) {
    receive(session.receivedApplicationContext)
    Task { @MainActor in self.changed() }
  }
  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor in self.changed() }
  }
  #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// The user switched to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
      Task { @MainActor in
        self.isNewWatch = true
        self.session.activate()
      }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
      Task { @MainActor in self.changed() }
    }
  #endif

  nonisolated func session(
    _ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void
  ) {
    nonisolated(unsafe) let reply = replyHandler
    // Only once it is saved here may the other side forget about it.
    Task { @MainActor in reply(self.sync.receive(data) ?? Data()) }
  }
  nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
    guard let data = info["parcel"] as? Data else { return }
    Task { @MainActor in self.deliver(data) }
  }
  nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
    // The file is gone as soon as this returns.
    guard let data = try? Data(contentsOf: file.fileURL) else { return }
    Task { @MainActor in self.deliver(data) }
  }
  nonisolated func session(
    _ session: WCSession, didReceiveApplicationContext context: [String: Any]
  ) { receive(context) }
  nonisolated private func receive(_ context: [String: Any]) {
    let device = context["device"] as? String
    let (calendar, made) = (context["calendar"] as? Data, context["made"] as? Date)
    Task { @MainActor in self.receive(device: device, calendar: calendar, made: made) }
  }
  nonisolated func session(
    _ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?
  ) {
    try? FileManager.default.removeItem(at: transfer.file.fileURL)
    // It is sent again when no answer comes.
  }
}
