import Foundation
import SwiftUI
#if canImport(AlarmKit)
import AlarmKit
#endif

/// The Alarms connector's native half. iOS has no public way to edit the
/// Clock app's alarms; AlarmKit (iOS 26) lets an app schedule its own
/// one-time alarms and list or cancel only those. A small ledger on this
/// phone records which alarms Nova made and the operation ids already
/// answered, so a repeated request never rings twice. Below iOS 26 the
/// connector is not available.
@MainActor final class NovaAlarms {
  static let shared = NovaAlarms()
  private var file: URL?
  private var ledger = Ledger()

  struct Ledger: Codable {
    struct Entry: Codable, Equatable {
      var kind: String, title: String?, fire: String?, alarmID: String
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
      switch tool {
      case "create": return try await create(input)
      case "list": return list()
      case "cancel": return try cancel(input)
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
    guard date > Date().addingTimeInterval(5) else { throw LocalAgentError("fire_date_in_past") }
    let fire = ISO8601DateFormatter().string(from: date)
    if let earlier = ledger.operations[operation] {
      guard earlier.kind == "create", earlier.title == title, earlier.fire == fire else { throw LocalAgentError("operation_conflict") }
      return ["status": "already_done", "alarm_id": earlier.alarmID, "fire_date": fire]
    }
    let id = UUID().uuidString
    // Recorded before the system call: if Nova is killed in between, the
    // retry finds the entry and does not schedule a second alarm.
    ledger.operations[operation] = .init(kind: "create", title: title, fire: fire, alarmID: id)
    try save()
    let alert: AlarmPresentation.Alert
    if #available(iOS 26.1, *) {
      alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title))
    } else {
      alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title), stopButton: AlarmButton(text: "OK", textColor: .white, systemImageName: "stop.circle"))
    }
    let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert), metadata: NovaAlarmMetadata(), tintColor: .orange)
    do {
      _ = try await AlarmManager.shared.schedule(id: UUID(uuidString: id)!, configuration: .alarm(schedule: .fixed(date), attributes: attributes))
    } catch {
      ledger.operations[operation] = nil
      try? save()
      throw LocalAgentError("alarm_failed")
    }
    return ["status": "completed", "alarm_id": id, "fire_date": fire]
  }

  @available(iOS 26.0, *)
  private func list() -> [String: Any] {
    let mine = Dictionary(ledger.operations.values.filter { $0.kind == "create" }.map { ($0.alarmID, $0) }, uniquingKeysWith: { first, _ in first })
    let live = ((try? AlarmManager.shared.alarms) ?? []).map { $0.id.uuidString }
    return ["alarms": live.compactMap { id -> [String: String]? in
      guard let entry = mine[id] else { return nil }
      return ["alarm_id": id, "title": entry.title ?? "", "fire_date": entry.fire ?? ""]
    }]
  }

  @available(iOS 26.0, *)
  private func cancel(_ input: [String: Any]) throws -> [String: Any] {
    let operation = try operationID(input)
    guard let id = input["alarm_id"] as? String, let uuid = UUID(uuidString: id) else { throw LocalAgentError("invalid_alarm_id") }
    if let earlier = ledger.operations[operation] {
      guard earlier.kind == "cancel", earlier.alarmID == id else { throw LocalAgentError("operation_conflict") }
      return ["status": "already_done", "alarm_id": id]
    }
    // Only alarms Nova itself made.
    guard ledger.operations.values.contains(where: { $0.kind == "create" && $0.alarmID == id }) else {
      throw LocalAgentError("alarm_not_owned")
    }
    ledger.operations[operation] = .init(kind: "cancel", title: nil, fire: nil, alarmID: id)
    try save()
    do { try AlarmManager.shared.cancel(id: uuid) } catch {
      // Already rang or was removed: the alarm is gone either way.
      return ["status": "completed", "alarm_id": id, "note": "not_scheduled"]
    }
    return ["status": "completed", "alarm_id": id]
  }
  #endif
}
