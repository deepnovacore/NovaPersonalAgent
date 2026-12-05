import SwiftUI
import UIKit
import WidgetKit

/// Home-screen and Lock Screen widgets. The app writes a snapshot of the
/// user's todos and today's brief into the App Group (NovaWidgetBridge);
/// these pick what belongs to today themselves, so they stay right past
/// midnight without the app.
@main
struct NovaWidgetBundle: WidgetBundle {
  var body: some Widget {
    NovaTodayWidget()
    NovaAskWidget()
  }
}

struct NovaTodayWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "NovaToday", provider: NovaProvider()) { entry in
      NovaTodayView(entry: entry)
    }
    .configurationDisplayName(NovaCopy.current.todayName)
    .description(NovaCopy.current.todayDescription)
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
  }
}

struct NovaAskWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "NovaAsk", provider: NovaProvider()) { entry in
      NovaAskView(entry: entry)
    }
    .configurationDisplayName(NovaCopy.current.ask(NovaSnapshot.load().assistant))
    .description(NovaCopy.current.askDescription)
    .supportedFamilies([.systemSmall])
  }
}

// MARK: - Data

struct NovaTodo: Decodable, Hashable {
  let id: String
  let title: String
  let due: String?
}

struct NovaBrief: Decodable, Hashable {
  let key: String
  let title: String
  let detail: String?
  let kind: String
  let day: String
}

struct NovaOpening: Decodable, Hashable {
  let text: String
  let day: String
}

struct NovaSnapshot: Decodable {
  var lang: String = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh" : "en"
  var assistant: String = "Nova"
  var todos: [NovaTodo] = []
  var opening: NovaOpening?
  var briefs: [NovaBrief] = []

  enum CodingKeys: String, CodingKey { case lang, assistant, todos, opening, briefs }

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let lang = try? c.decode(String.self, forKey: .lang) { self.lang = lang }
    if let name = try? c.decode(String.self, forKey: .assistant), !name.isEmpty { assistant = name }
    todos = (try? c.decode([NovaTodo].self, forKey: .todos)) ?? []
    opening = try? c.decode(NovaOpening.self, forKey: .opening)
    briefs = (try? c.decode([NovaBrief].self, forKey: .briefs)) ?? []
  }

  static var folder: URL? {
    guard let group = (Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String).flatMap({ $0.isEmpty ? nil : $0 }),
          let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    return base.appendingPathComponent("widgets", isDirectory: true)
  }

  static func load() -> NovaSnapshot {
    guard let file = folder?.appendingPathComponent("snapshot.json"),
          let data = try? Data(contentsOf: file),
          let snapshot = try? JSONDecoder().decode(NovaSnapshot.self, from: data) else { return NovaSnapshot() }
    return snapshot
  }

  static func avatar() -> UIImage? {
    guard let file = folder?.appendingPathComponent("avatar.png") else { return nil }
    return UIImage(contentsOfFile: file.path)
  }
}

/// One moment's view of the snapshot: today's part of it.
struct NovaEntry: TimelineEntry {
  let date: Date
  let snapshot: NovaSnapshot
  let avatar: UIImage?

  var copy: NovaCopy { NovaCopy(lang: snapshot.lang) }
  var today: String { NovaEntry.dayKey(date) }

  static func dayKey(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  /// Open todos, soonest first (the app already sorted them).
  var todos: [NovaTodo] { snapshot.todos }

  /// What needs doing today or is already late.
  var dueNow: [NovaTodo] { todos.filter { ($0.due ?? "9999") <= today } }

  /// The most urgent todo: late or today first, then the next dated one.
  var next: NovaTodo? { todos.first }

  /// The brief's opening, only on the day it was written.
  var opening: String? { snapshot.opening.flatMap { $0.day == today ? $0.text : nil } }

  var briefs: [NovaBrief] { snapshot.briefs.filter { $0.day == today } }

  /// Others due today besides [next].
  var moreToday: Int {
    guard let next else { return 0 }
    return dueNow.filter { $0 != next }.count
  }

  var empty: Bool { todos.isEmpty && briefs.isEmpty }

  static let placeholder = NovaEntry(date: Date(), snapshot: {
    var s = NovaSnapshot()
    let today = NovaEntry.dayKey(Date())
    s.todos = [NovaTodo(id: "1", title: s.lang == "zh" ? "交第四季度周报" : "Send the Q4 report", due: today)]
    return s
  }(), avatar: nil)
}

struct NovaProvider: TimelineProvider {
  func placeholder(in context: Context) -> NovaEntry { .placeholder }

  func getSnapshot(in context: Context, completion: @escaping (NovaEntry) -> Void) {
    let snapshot = NovaSnapshot.load()
    completion(context.isPreview && snapshot.todos.isEmpty ? .placeholder : NovaEntry(date: Date(), snapshot: snapshot, avatar: NovaSnapshot.avatar()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<NovaEntry>) -> Void) {
    let now = Date()
    let snapshot = NovaSnapshot.load(), avatar = NovaSnapshot.avatar()
    var entries = [NovaEntry(date: now, snapshot: snapshot, avatar: avatar)]
    // A new day changes what "today" is, with or without the app. A calendar
    // day, not 86,400 s: a 25-hour day would land on today's midnight. The
    // app reloads the timelines whenever the snapshot changes, so nothing
    // else needs polling.
    let calendar = Calendar.current
    let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
      ?? now.addingTimeInterval(86_400)
    entries.append(NovaEntry(date: midnight, snapshot: snapshot, avatar: avatar))
    completion(Timeline(entries: entries, policy: .after(midnight)))
  }
}

// MARK: - Links

enum NovaLink {
  /// The app's per-install link token (NovaWidgetBridge), which lets a tap
  /// start a voice call.
  private static var token: String? {
    guard let file = NovaSnapshot.folder?.appendingPathComponent("link-token") else { return nil }
    return try? String(contentsOf: file, encoding: .utf8)
  }

  static func url(_ route: String) -> URL {
    let scheme = ((Bundle.main.object(forInfoDictionaryKey: "NovaAppScheme") as? String) ?? "nova").lowercased()
    var components = URLComponents()
    components.scheme = scheme
    components.host = route
    if let token { components.queryItems = [URLQueryItem(name: "k", value: token)] }
    return components.url ?? URL(string: "nova://\(route)")!
  }
  static var timeline: URL { url("timeline") }
  static var chat: URL { url("chat") }
  static var voice: URL { url("voice") }
}

// MARK: - Copy

struct NovaCopy {
  let lang: String
  var zh: Bool { lang == "zh" }

  static var current: NovaCopy { NovaCopy(lang: NovaSnapshot.load().lang) }

  var todayName: String { zh ? "今天" : "Today" }
  var todayDescription: String { zh ? "今天要做的事和晨间简报。" : "What's on today, and the morning brief." }
  var askDescription: String { zh ? "一按就能开口。" : "One tap to start talking." }
  var eyebrow: String { zh ? "今天" : "Today" }
  var myPlans: String { zh ? "我的安排" : "My plans" }
  var free: String { zh ? "今天没有安排，难得轻松" : "A free day today" }
  func ask(_ name: String) -> String { zh ? "问 \(name)" : "Ask \(name)" }
  func tellPlans(_ name: String) -> String { zh ? "跟 \(name) 说说计划 ›" : "Tell \(name) your plans ›" }
  func tellToday(_ name: String) -> String { zh ? "跟 \(name) 说说今天的计划" : "Tell \(name) about today" }
  var askFallback: String { zh ? "今天想做点什么？" : "What's on your mind today?" }
  func more(_ n: Int) -> String { zh ? "还有 \(n) 件安排" : "\(n) more today" }
  func briefsCount(_ plans: Int, _ briefs: Int) -> String {
    var parts: [String] = []
    if plans > 0 { parts.append(zh ? "\(plans) 个安排" : "\(plans) \(plans == 1 ? "plan" : "plans")") }
    if briefs > 0 { parts.append(zh ? "\(briefs) 条晨间简报" : "\(briefs) \(briefs == 1 ? "brief" : "briefs")") }
    return parts.joined(separator: " · ")
  }

  func date(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
    f.setLocalizedDateFormatFromTemplate(zh ? "MMMdEEE" : "EEEMMMd")
    return f.string(from: date)
  }

  /// How a due day reads beside a todo; nil for none.
  func due(_ due: String?, today: Date) -> (text: String, urgent: Bool)? {
    guard let due, let day = NovaCopy.parse(due) else { return nil }
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: today), to: day).day ?? 0
    switch days {
    case ..<0: return (zh ? "已逾期" : "Overdue", true)
    case 0: return (zh ? "今天" : "Today", true)
    case 1: return (zh ? "明天" : "Tomorrow", false)
    case 2...6:
      let f = DateFormatter()
      f.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
      f.dateFormat = zh ? "EEE" : "EEE"
      return (f.string(from: day), false)
    default:
      let f = DateFormatter()
      f.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
      f.setLocalizedDateFormatFromTemplate("Md")
      return (f.string(from: day), false)
    }
  }

  /// The small widget's label above the next todo.
  func nextLabel(_ due: String?, today: Date) -> (text: String, urgent: Bool) {
    guard let label = self.due(due, today: today) else { return (zh ? "待办" : "To-do", false) }
    if label.text == (zh ? "今天" : "Today") { return (zh ? "今天截止" : "Due today", true) }
    return label
  }

  static func parse(_ day: String) -> Date? {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: day)
  }
}
