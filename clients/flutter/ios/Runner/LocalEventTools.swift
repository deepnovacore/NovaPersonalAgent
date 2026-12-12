import Foundation
import EventKit
import UIKit
import CryptoKit

@MainActor final class LocalEventTools {
  private let store = EKEventStore()
  func permission(_ scope: String, requestIfNeeded: Bool = true) async throws {
    let entity: EKEntityType = scope == "calendar" ? .event : .reminder
    let status = EKEventStore.authorizationStatus(for: entity)
    if status == .fullAccess { return }
    // Already refused, or add-only events (which cannot read): only Settings
    // can change it.
    if status == .denied || status == .restricted || status == .writeOnly {
      NovaPermissionLog.info("\(scope) needs Settings (status \(status.rawValue))")
      throw LocalAgentError("permission_required_in_settings")
    }
    // Undecided: only NearSide on screen may show the dialog; a background wake
    // asks the user to come back rather than sending them to Settings.
    guard requestIfNeeded else { throw LocalAgentError("foreground_required") }
    guard await NovaPermissionPrompts.readyToPrompt() else {
      NovaPermissionLog.error("\(scope) prompt skipped: app not active (\(NovaPermissionLog.appState))")
      throw LocalAgentError("foreground_required")
    }
    let store = self.store
    NovaPermissionLog.info("\(scope) prompting")
    let allowed = await NovaPermissionPrompts.shared.prompt(scope) {
      NovaPermissionPrompts.shared.noteFailure(scope, false)
      do { return try await (entity == .event ? store.requestFullAccessToEvents() : store.requestFullAccessToReminders()) } catch {
        NovaPermissionPrompts.shared.noteFailure(scope, true)
        NovaPermissionLog.error("\(scope) EventKit request failed: \(error)")
        return false
      }
    }
    // The store is shared by both scopes and may have read before this grant.
    if allowed { store.reset() }
    let after = EKEventStore.authorizationStatus(for: entity)
    NovaPermissionLog.info("\(scope) prompt result allowed=\(allowed) status=\(after.rawValue)")
    // Still undecided means the dialog never got an answer: EventKit failed or
    // the dialog timed out while NearSide is on screen (permission_request_failed),
    // or NearSide left the screen before it came up (foreground_required). Every
    // caller that shared the dialog reports the same one.
    guard allowed else {
      guard after == .notDetermined else { throw LocalAgentError("permission_denied") }
      throw LocalAgentError(NovaPermissionPrompts.shared.failed(scope) || NovaPermissionPrompts.onScreen ? "permission_request_failed" : "foreground_required")
    }
  }
  private func fingerprint(_ value: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  static func holidayCalendar(_ title: String) -> Bool {
    title.range(of: "节假日|节气|假期|農曆|农历|holiday|solar term", options: [.regularExpression, .caseInsensitive]) != nil
  }
  private func event(_ value: EKEvent) -> [String: Any] {
    var row: [String: Any] = ["id": value.eventIdentifier ?? "", "title": value.title ?? "", "note": value.notes ?? "",
      "start": ISO8601DateFormatter().string(from: value.startDate), "end": ISO8601DateFormatter().string(from: value.endDate),
      "calendar_id": value.calendar.calendarIdentifier, "all_day": value.isAllDay,
      "modified_at": value.lastModifiedDate.map { ISO8601DateFormatter().string(from: $0) } ?? "",
      "editable": value.calendar.allowsContentModifications && !value.hasRecurrenceRules && !value.hasAttendees,
      "location": value.location ?? ""]
    // The first alert counted in whole minutes before the start, when there is one.
    if let offset = value.alarms?.compactMap({ $0.absoluteDate == nil ? $0.relativeOffset : nil }).first, offset <= 0 {
      row["alarm_minutes"] = Int((-offset / 60).rounded())
    }
    row["version"] = fingerprint(row); return row
  }
  private func reminder(_ value: EKReminder) -> [String: Any] {
    var row: [String: Any] = ["id": value.calendarItemIdentifier, "title": value.title ?? "", "note": value.notes ?? "",
      "completed": value.isCompleted, "calendar_id": value.calendar.calendarIdentifier,
      "editable": value.calendar.allowsContentModifications && !value.hasRecurrenceRules,
      "modified_at": value.lastModifiedDate.map { ISO8601DateFormatter().string(from: $0) } ?? "",
      "due": value.dueDateComponents.flatMap { ($0.calendar ?? Calendar.current).date(from: $0) }.map { ISO8601DateFormatter().string(from: $0) } ?? ""]
    row["version"] = fingerprint(row); return row
  }
  func observe(_ scope: String, input: [String: Any] = [:]) async throws -> [String: Any] {
    let limit = input["limit"] as? Int ?? 50
    guard (1...200).contains(limit) else { throw LocalAgentError("invalid_query_limit") }
    let includeCompleted = input["include_completed"] as? Bool ?? false
    let type: EKEntityType = scope == "calendar" ? .event : .reminder
    // skip_holidays (the timeline): public-holiday and solar-term calendars
    // say nothing about the user. Same pattern as Android's
    // LocalEventTools.holidayCalendar.
    let skipHolidays = input["skip_holidays"] as? Bool == true
    let calendars = store.calendars(for: type).filter { !skipHolidays || !Self.holidayCalendar($0.title) }
    let rows: [[String: Any]]
    // More found than `limit`: what the rows lack was not deleted (the `sources` log must not delete it).
    let truncated: Bool
    if type == .event {
      let from = input["start"] == nil ? Calendar.current.startOfDay(for: Date()) : date(input["start"])
      let to = input["end"] == nil ? from?.addingTimeInterval(30 * 86400) : date(input["end"])
      guard let from, let to, to > from, to.timeIntervalSince(from) <= 366 * 86400 else { throw LocalAgentError("invalid_query_dates") }
      let found = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: calendars)).sorted { $0.startDate < $1.startDate }.prefix(limit + 1)
      truncated = found.count > limit
      rows = found.prefix(limit).map(event)
    } else {
      let found: [EKReminder] = try await withCheckedThrowingContinuation { continuation in
        store.fetchReminders(matching: store.predicateForReminders(in: calendars)) { values in
          guard let values = values else { continuation.resume(throwing: LocalAgentError("reminders_read_failed")); return }
          continuation.resume(returning: values)
        }
      }
      let kept = found.filter { includeCompleted || !$0.isCompleted }.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }.prefix(limit + 1)
      truncated = kept.count > limit
      rows = kept.prefix(limit).map(reminder)
    }
    return ["scope": scope, "available": true, "items": rows, "limit": limit, "truncated": truncated, "window": scope == "calendar" ? "requested_range_or_next_30_days" : (includeCompleted ? "all" : "incomplete"),
      "calendars": calendars.map { ["id": $0.calendarIdentifier, "title": $0.title, "editable": $0.allowsContentModifications] as [String: Any] }]
  }
  // Validation runs before approval and immediately before committing the write.
  func validate(_ action: [String: Any], scope: String) throws {
    guard Set(action.keys).isSubset(of: ["tool", "input"]), action["tool"] as? String == scope,
      let input = action["input"] as? [String: Any], let op = input["op"] as? String,
      ["create", "update"].contains(op),
      Set(input.keys).isSubset(of: scope == "calendar" ? ["op", "id", "expected_version", "calendar_id", "title", "note", "start", "end", "location", "alarm_minutes"] : ["op", "id", "expected_version", "calendar_id", "title", "note", "due", "completed"]) else { throw LocalAgentError("invalid_native_action") }
    if let alarm = input["alarm_minutes"] {
      guard CFGetTypeID(alarm as CFTypeRef) == CFNumberGetTypeID(), let minutes = alarm as? Int, (0...10080).contains(minutes) else { throw LocalAgentError("invalid_alarm") }
    }
    for (key, limit) in [("title", 200), ("note", 4000), ("location", 200)] where input[key] != nil {
      guard let value = input[key] as? String, value.count <= limit, key != "title" || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LocalAgentError("invalid_\(key)") }
    }
    if op == "create" {
      guard input["id"] == nil, input["expected_version"] == nil, input["title"] is String else { throw LocalAgentError("invalid_native_action") }
      _ = try target(input, scope: scope)
      if scope == "calendar" {
        guard let start = date(input["start"]), let end = date(input["end"]), end > start else { throw LocalAgentError("invalid_event_dates") }
      }
    } else {
      guard input["calendar_id"] == nil, let id = input["id"] as? String, let expected = input["expected_version"] as? String else { throw LocalAgentError("version_required") }
      let row: [String: Any]
      if scope == "calendar" {
        guard let existing = store.event(withIdentifier: id) else { throw LocalAgentError("item_not_found") }
        row = event(existing)
        let start = input["start"] == nil ? existing.startDate : date(input["start"])
        let end = input["end"] == nil ? existing.endDate : date(input["end"])
        guard let start = start, let end = end, end > start else { throw LocalAgentError("invalid_event_dates") }
      } else {
        guard let existing = store.calendarItem(withIdentifier: id) as? EKReminder else { throw LocalAgentError("item_not_found") }
        row = reminder(existing)
      }
      guard row["editable"] as? Bool == true, row["version"] as? String == expected else { throw LocalAgentError("version_conflict") }
    }
    if input["due"] != nil && date(input["due"]) == nil { throw LocalAgentError("invalid_due") }
    if input["completed"] != nil && CFGetTypeID(input["completed"] as CFTypeRef) != CFBooleanGetTypeID() { throw LocalAgentError("invalid_completed") }
  }
  // The calendar a new item goes to: the calendar_id shown on the approval
  // card, else the system default for new items (all a write-only grant can
  // see). A named calendar that cannot be written fails rather than landing
  // somewhere the user did not approve.
  private func target(_ input: [String: Any], scope: String) throws -> EKCalendar {
    let mask: EKEntityMask = scope == "calendar" ? .event : .reminder
    func usable(_ calendar: EKCalendar?) -> EKCalendar? {
      guard let calendar, calendar.allowsContentModifications, calendar.allowedEntityTypes.contains(mask) else { return nil }
      return calendar
    }
    if let id = input["calendar_id"] as? String, !id.isEmpty {
      guard let found = usable(store.calendar(withIdentifier: id)) else { throw LocalAgentError("calendar_not_writable") }
      return found
    }
    guard let fallback = usable(scope == "calendar" ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()) else { throw LocalAgentError("calendar_required") }
    return fallback
  }
  // ISO8601 with or without fractional seconds and offset; a missing offset
  // means the phone's current time zone, a bare date is that day's start.
  private func date(_ value: Any?) -> Date? {
    guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
    for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
      let formatter = ISO8601DateFormatter(); formatter.formatOptions = options
      if let parsed = formatter.date(from: text) { return parsed }
    }
    for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
      let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = .current; formatter.dateFormat = format
      if let parsed = formatter.date(from: text) { return parsed }
    }
    return nil
  }
  // The calendar_save and reminders_save tools, after the user confirmed
  // them in chat. Never prompts: the host asks for Reminders first, and
  // Calendar must already be allowed. Add-only (iOS 17 write-only) access is
  // enough to create an event; changing one needs full access. Reminders has
  // no add-only grant.
  func save(_ action: [String: Any], scope: String) throws -> [String: Any] {
    if scope == "reminders" {
      guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { throw LocalAgentError("permission_required_in_settings") }
      return try execute(action, scope: scope)
    }
    guard scope == "calendar" else { throw LocalAgentError("invalid_native_scope") }
    let status = EKEventStore.authorizationStatus(for: .event)
    guard status == .fullAccess || status == .writeOnly else { throw LocalAgentError("calendar_permission_required") }
    if status == .writeOnly, (action["input"] as? [String: Any])?["op"] as? String == "update" { throw LocalAgentError("permission_required_in_settings") }
    return try execute(action, scope: scope)
  }
  func execute(_ action: [String: Any], scope: String) throws -> [String: Any] {
    try validate(action, scope: scope)
    let input = action["input"] as! [String: Any], create = input["op"] as? String == "create"
    if scope == "calendar" {
      guard let value = create ? EKEvent(eventStore: store) : store.event(withIdentifier: input["id"] as! String) else { throw LocalAgentError("item_not_found") }
      if create {
        let calendar = try target(input, scope: scope)
        value.calendar = calendar
      } else if event(value)["version"] as? String != input["expected_version"] as? String { throw LocalAgentError("version_conflict") }
      if let title = input["title"] as? String { value.title = title }
      if let note = input["note"] as? String { value.notes = note }
      if let start = date(input["start"]) { value.startDate = start }
      if let end = date(input["end"]) { value.endDate = end }
      if let location = input["location"] as? String { value.location = location.isEmpty ? nil : location }
      if let minutes = input["alarm_minutes"] as? Int { value.alarms = [EKAlarm(relativeOffset: TimeInterval(-minutes * 60))] }
      try store.save(value, span: .thisEvent, commit: true)
      return event(value)
    }
    guard let value = create ? EKReminder(eventStore: store) : store.calendarItem(withIdentifier: input["id"] as! String) as? EKReminder else { throw LocalAgentError("item_not_found") }
    if create {
      let calendar = try target(input, scope: scope)
      value.calendar = calendar
    } else if reminder(value)["version"] as? String != input["expected_version"] as? String { throw LocalAgentError("version_conflict") }
    if let title = input["title"] as? String { value.title = title }
    if let note = input["note"] as? String { value.notes = note }
    if let due = date(input["due"]) {
      value.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .timeZone], from: due)
      // A due time alone does not notify: the alert at that moment is what
      // makes "remind me at 8" ring. Relative and location alerts the user
      // set stay; only an alert at a fixed time moves with the due time.
      let kept = (value.alarms ?? []).filter { $0.absoluteDate == nil }
      value.alarms = kept + [EKAlarm(absoluteDate: due)]
    }
    if let completed = input["completed"] as? Bool { value.isCompleted = completed }
    try store.save(value, commit: true)
    // Read back from the store: only a reminder EventKit now holds counts.
    guard let saved = store.calendarItem(withIdentifier: value.calendarItemIdentifier) as? EKReminder,
      saved.title == value.title else { throw LocalAgentError("reminder_not_saved") }
    var row = reminder(saved)
    row["verified"] = true
    row["alert"] = saved.alarms?.isEmpty == false
    return row
  }
}
