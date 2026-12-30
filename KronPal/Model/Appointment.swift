import Foundation

nonisolated struct Appointment: Codable, Identifiable, Equatable {
  enum Kind: String, Codable { case event, travel, rest }
  var id = UUID()
  var title: String
  var start: Date
  var duration: Int
  var kind: Kind = .event
  var allDay = false
  var externalID: String?
  var calendarID: String?
  var details: EventDetails?
  /// Shown, but its time can still be planned.
  var isFree: Bool { details?.isFree == true }
  var end: Date { start.addingTimeInterval(Double(duration) * 60) }
}
/// What else is known about an event from Apple Calendar.
nonisolated enum EventAvailability: String, Codable { case tentative, unavailable }
nonisolated struct EventDetails: Codable, Equatable {
  /// Marked as free in Apple Calendar, such as a birthday or a holiday.
  var isFree: Bool?
  /// Neither free nor simply busy.
  var availability: EventAvailability?
  /// Where the time of the event belongs. Nil for all-day events and those that have the same time of
  /// day everywhere.
  var timeZone: String?
  var location: String?
  var notes: String?
  /// The link in its own field of Apple Calendar.
  var link: String?
  var repeats: EventRepeat?
  /// When Apple Calendar notifies on all devices, in minutes before the start.
  var alerts: [Int]?
  /// Alerts KronPal does not show, so that an event can come back with them: minutes after the start,
  /// and exact times.
  var lateAlerts: [Int]?
  var alertDates: [Date]?
  var hasGuests: Bool?
}
