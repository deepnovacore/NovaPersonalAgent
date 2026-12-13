import Foundation
import SwiftUI
#if canImport(AlarmKit)
import AlarmKit
#endif

/// The Alarms connector's native half. iOS has no public way to edit the
/// Clock app's alarms; AlarmKit (iOS 26) lets an app schedule its own
/// one-time alarms and list or cancel only those. A small ledger on this
/// phone records which alarms NearSide made and the operation ids already
/// answered, so a repeated request never rings twice. Below iOS 26 the
/// connector is not available.
@MainActor final class NovaAlarms {
  static let shared = NovaAlarms()
  private var file: URL?
  private var ledger = Ledger()

  struct Ledger: Codable {
    /// `create` keeps the request as made (its replay fingerprint) and the
    /// alarm's stable id; `now*` hold what a later move or rename changed,
    /// `nowID` the AlarmKit id ringing now. `update` keeps its request
    /// (nil for an omitted field). `move` (key `pending:<id>`) is a move
    /// half done: recorded before the new alarm is scheduled, settled on
    /// the next run.
    struct Entry: Codable, Equatable {
      var kind: String, title: String?, fire: String?, alarmID: String
      var nowID: String?, nowTitle: String?, nowFire: String?
    }
    var operations: [String: Entry] = [:]
  }

  /// The ledger lives next to the Space's other native state.
  func bind(spaceId: String) {
    guard let folder = try? NovaSpaceScope.supportDirectory(spaceId) else { return }
    let url = folder.appendingPathComponent("alarms-v1.json")
    guard file != url else { return }
    file = url
    ledger = (try? JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url))) ?? Ledger()
    // A move cut short by a crash leaves the old and new alarms both set;
    // settle it now rather than at the next alarm request, so the old one
    // does not ring as well.
    #if canImport(AlarmKit)
    if #available(iOS 26.0, *), status == "granted" { settleMoves() }
    #endif
  }

  private func save() throws {
    guard let file else { throw LocalAgentError("local_runtime_unavailable") }
    try JSONEncoder().encode(ledger).write(to: file, options: [.atomic, .completeFileProtection])
  }

  static var supported: Bool {
    #if canImport(AlarmKit)
    if #available(iOS 26.0, *) { return true }
    #endif
    return false
  }

  /// The permission row's status, in the shared vocabulary.
  var status: String {
    #if canImport(AlarmKit)
    if #available(iOS 26.0, *) {
      switch AlarmManager.shared.authorizationState {
      case .notDetermined: return "not_determined"
      case .authorized: return "granted"
      default: return "denied"
      }
    }
    #endif
    return "unsupported"
  }

  /// Connect: asks once, through the shared one-at-a-time prompts.
  func request() async {
    #if canImport(AlarmKit)
    if #available(iOS 26.0, *) {
      guard AlarmManager.shared.authorizationState == .notDetermined else { return }
      _ = await NovaPermissionPrompts.shared.prompt("alarms") { [self] in
        guard AlarmManager.shared.authorizationState == .notDetermined else { return status == "granted" }
        return (try? await AlarmManager.shared.requestAuthorization()) == .authorized
      }
    }
    #endif
  }

  func run(_ tool: String, _ input: [String: Any]) async throws -> [String: Any] {
    #if canImport(AlarmKit)
    if #available(iOS 26.0, *) {
      guard status == "granted" else { throw LocalAgentError("alarms_not_authorized") }
      settleMoves()
      switch tool {
      case "create": return try await create(input)
      case "list": return try list(all: input["all"] as? Bool ?? false)
      case "cancel": return try cancel(input)
      case "update": return try await update(input)
      default: throw LocalAgentError("unsupported_command")
      }
    }
    #endif
    throw LocalAgentError("alarms_need_ios_26")
  }

  private func operationID(_ input: [String: Any]) throws -> String {
    guard let id = input["operation_id"] as? String, (8...80).contains(id.count),
          id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
      throw LocalAgentError("invalid_operation_id")
    }
    return id
  }

  /// ISO 8601 with an offset, seconds (and fractional seconds) optional: the
  /// chat's own time note reads 2026-11-29T14:05+08:00.
  static func parse(_ text: String) -> Date? {
    if let date = ISO8601DateFormatter().date(from: text) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: text) { return date }
    let minutes = DateFormatter()
    minutes.locale = Locale(identifier: "en_US_POSIX")
    minutes.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
    return minutes.date(from: text)
  }

  #if canImport(AlarmKit)
  @available(iOS 26.0, *)
  struct NovaAlarmMetadata: AlarmMetadata {}

  @available(iOS 26.0, *)
  private func create(_ input: [String: Any]) async throws -> [String: Any] {
    let operation = try operationID(input)
    guard let title = (input["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !title.isEmpty, title.count <= 100 else { throw LocalAgentError("invalid_title") }
    // An offset is required: "07:30" without a zone would ring at the
    // wrong time for anyone but the model's guess.
    guard let text = input["fire_date"] as? String, let date = Self.parse(text) else { throw LocalAgentError("invalid_fire_date") }
    let fire = ISO8601DateFormatter().string(from: date)
    // A replay is answered before the time check: it may come after the
    // alarm has rung.
    if let earlier = ledger.operations[operation] {
      guard earlier.kind == "create", earlier.title == title, earlier.fire == fire else { throw LocalAgentError("operation_conflict") }
      return ["status": "already_done", "alarm_id": earlier.alarmID, "fire_date": fire]
    }
    guard date > Date().addingTimeInterval(5) else { throw LocalAgentError("fire_date_in_past") }
    let id = UUID().uuidString
    // Recorded before the system call: if NearSide is killed in between, the
    // retry finds the entry and does not schedule a second alarm.
    ledger.operations[operation] = .init(kind: "create", title: title, fire: fire, alarmID: id)
    try save()
    let bound = file
    do {
      try await schedule(UUID(uuidString: id)!, title: title, date: date)
    } catch {
      if file == bound {
        ledger.operations[operation] = nil
        try? save()
      }
      throw LocalAgentError("alarm_failed")
    }
    return ["status": "completed", "alarm_id": id, "fire_date": fire]
  }

  @available(iOS 26.0, *)
  private func schedule(_ id: UUID, title: String, date: Date) async throws {
    let alert: AlarmPresentation.Alert
    if #available(iOS 26.1, *) {
      alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title))
    } else {
      alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title), stopButton: AlarmButton(text: "OK", textColor: .white, systemImageName: "stop.circle"))
    }
    let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert), metadata: NovaAlarmMetadata(), tintColor: .orange)
    _ = try await AlarmManager.shared.schedule(id: id, configuration: .alarm(schedule: .fixed(date), attributes: attributes))
  }

  /// The ledger key of the create entry that made this alarm.
  private func creation(_ id: String) -> String? {
    ledger.operations.first { $0.value.kind == "create" && $0.value.alarmID == id }?.key
  }

  /// The AlarmKit alarms scheduled now. A failed read throws rather than
  /// pass for "none": that would mark every alarm as rung.
  @available(iOS 26.0, *)
  private func liveIDs() throws -> Set<String> {
    do { return Set(try AlarmManager.shared.alarms.map { $0.id.uuidString }) } catch {
      throw LocalAgentError("alarm_read_failed")
    }
  }

  /// Cancels an alarm; true once it is no longer scheduled, whether
  /// cancelled now or already rung or removed.
  @available(iOS 26.0, *)
  private func retire(_ id: String) -> Bool {
    guard let uuid = UUID(uuidString: id) else { return true }
    if (try? AlarmManager.shared.cancel(id: uuid)) != nil { return true }
    guard let live = try? liveIDs() else { return false }
    return !live.contains(id)
  }

  /// Settles moves cut short (NearSide killed between scheduling the new alarm
  /// and recording it): the new one is ringing, so finish the move; it is
  /// not, so drop it and the old alarm stands.
  /// A new alarm missing here may have rung already, or never been made (the
  /// move is recorded before it is scheduled); the two look alike. Keeping
  /// the old one may ring twice, never loses an alarm (12-13: rather twice).
  @available(iOS 26.0, *)
  private func settleMoves() {
    let pending = ledger.operations.filter { $0.value.kind == "move" }
    guard !pending.isEmpty, let live = try? liveIDs() else { return }
    for (key, move) in pending {
      guard let next = move.nowID, live.contains(next), let made = creation(move.alarmID),
            var entry = ledger.operations[made] else { ledger.operations[key] = nil; continue }
      let old = entry.nowID ?? entry.alarmID
      if old != next, !retire(old) {
        // The old alarm will not go: take back the new one, the old stands.
        // Neither goes: keep the move for the next run rather than lose one.
        if retire(next) { ledger.operations[key] = nil }
        continue
      }
      ledger.operations[key] = nil
      entry.nowID = next; entry.nowTitle = move.nowTitle; entry.nowFire = move.nowFire
      ledger.operations[made] = entry
    }
    try? save()
  }

  /// Moves or renames one of NearSide's alarms. The new alarm is scheduled
  /// before the old one goes, so a failure never loses it, and the
  /// alarm_id stays the same for the chat card and 朝暮.
  @available(iOS 26.0, *)
  private func update(_ input: [String: Any]) async throws -> [String: Any] {
    let operation = try operationID(input)
    guard let id = input["alarm_id"] as? String, UUID(uuidString: id) != nil else { throw LocalAgentError("invalid_alarm_id") }
    var asked: String?
    if let next = input["title"] as? String {
      let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed.count <= 100 else { throw LocalAgentError("invalid_title") }
      asked = trimmed
    }
    var askedDate: Date?
    if let text = input["fire_date"] as? String {
      guard let parsed = Self.parse(text) else { throw LocalAgentError("invalid_fire_date") }
      askedDate = parsed
    }
    let askedFire = askedDate.map { ISO8601DateFormatter().string(from: $0) }
    guard asked != nil || askedFire != nil else { throw LocalAgentError("nothing_to_update") }
    // Replays are answered from the receipt, before any check of the
    // alarm as it is now.
    if let earlier = ledger.operations[operation] {
      guard earlier.kind == "update", earlier.alarmID == id, earlier.title == asked, earlier.fire == askedFire else { throw LocalAgentError("operation_conflict") }
      return ["status": "already_done", "alarm_id": id]
    }
    guard let key = creation(id), let made = ledger.operations[key] else { throw LocalAgentError("alarm_not_owned") }
    let title = asked ?? made.nowTitle ?? made.title ?? ""
    let fire = askedFire ?? made.nowFire ?? made.fire ?? ""
    guard let date = Self.parse(fire), date > Date().addingTimeInterval(5) else { throw LocalAgentError("fire_date_in_past") }
    let old = made.nowID ?? made.alarmID
    guard try liveIDs().contains(old), UUID(uuidString: old) != nil else { throw LocalAgentError("alarm_not_scheduled") }
    let next = UUID()
    let pendingKey = "pending:\(id)"
    ledger.operations[pendingKey] = .init(kind: "move", title: nil, fire: nil, alarmID: id, nowID: next.uuidString, nowTitle: title, nowFire: fire)
    try save()
    let bound = file
    do {
      try await schedule(next, title: title, date: date)
    } catch {
      if file == bound {
        ledger.operations[pendingKey] = nil
        try? save()
      }
      throw LocalAgentError("alarm_failed")
    }
    // Another Space took over meanwhile: its next run settles this move.
    guard file == bound else { throw LocalAgentError("space_changed") }
    // Both would ring, and the list would show only the new one: the move
    // completes only once the old alarm is gone.
    guard retire(old) else {
      if retire(next.uuidString) {
        ledger.operations[pendingKey] = nil
        try? save()
      }
      throw LocalAgentError("alarm_failed")
    }
    var entry = made
    entry.nowID = next.uuidString; entry.nowTitle = title; entry.nowFire = fire
    ledger.operations[key] = entry
    ledger.operations[pendingKey] = nil
    ledger.operations[operation] = .init(kind: "update", title: asked, fire: askedFire, alarmID: id)
    try save()
    return ["status": "completed", "alarm_id": id, "title": title, "fire_date": fire]
  }

  /// NearSide's alarms, by their stable alarm_id. By default only those still
  /// scheduled (what the model sees); with `all`, also the ones that rang
  /// (`done`) or were cancelled, so a chat card can say what became of it.
  @available(iOS 26.0, *)
  private func list(all: Bool) throws -> [String: Any] {
    let live = try liveIDs()
    let cancelled = Set(ledger.operations.values.filter { $0.kind == "cancel" }.map(\.alarmID))
    var rows: [[String: String]] = []
    for entry in ledger.operations.values where entry.kind == "create" {
      let state = live.contains(entry.nowID ?? entry.alarmID) ? "scheduled" : cancelled.contains(entry.alarmID) ? "cancelled" : "done"
      guard all || state == "scheduled" else { continue }
      var row = ["alarm_id": entry.alarmID, "title": entry.nowTitle ?? entry.title ?? "", "fire_date": entry.nowFire ?? entry.fire ?? ""]
      if all { row["state"] = state }
      rows.append(row)
    }
    rows.sort { ($0["fire_date"] ?? "") < ($1["fire_date"] ?? "") }
    return ["alarms": rows]
  }

  @available(iOS 26.0, *)
  private func cancel(_ input: [String: Any]) throws -> [String: Any] {
    let operation = try operationID(input)
    guard let id = input["alarm_id"] as? String, let uuid = UUID(uuidString: id) else { throw LocalAgentError("invalid_alarm_id") }
    if let earlier = ledger.operations[operation] {
      guard earlier.kind == "cancel", earlier.alarmID == id else { throw LocalAgentError("operation_conflict") }
      return ["status": "already_done", "alarm_id": id]
    }
    // Only alarms NearSide itself made; a moved one rings under its new id.
    guard let key = creation(id), let made = ledger.operations[key] else {
      throw LocalAgentError("alarm_not_owned")
    }
    let ringing = made.nowID.flatMap(UUID.init(uuidString:)) ?? uuid
    // Recorded only once AlarmKit no longer lists it (cancelled now, or
    // already rang); a cancel that failed leaves no record, so a retry tries again.
    // A move cut short and not yet settled may have both alarms scheduled: both go.
    let moves = ledger.operations.filter { $0.value.kind == "move" && $0.value.alarmID == id }
    let ids = Set([ringing.uuidString] + moves.compactMap { $0.value.nowID })
    guard ids.allSatisfy(retire) else { throw LocalAgentError("alarm_failed") }
    for key in moves.keys { ledger.operations[key] = nil }
    ledger.operations[operation] = .init(kind: "cancel", title: nil, fire: nil, alarmID: id)
    do { try save() } catch {
      // Not on disk, so not done: a retry with this operation runs again (the alarm is gone, so it records then).
      ledger.operations[operation] = nil
      throw error
    }
    return ["status": "completed", "alarm_id": id]
  }
  #endif
}
