import AppIntents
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
    AppIntentConfiguration(kind: "NovaToday", intent: NovaDaysIntent.self, provider: NovaDaysProvider()) { entry in
      NovaTodayView(entry: entry)
    }
    .configurationDisplayName(NovaCopy.current.todayName)
    .description(NovaCopy.current.todayDescription)
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
  }
}

struct NovaAskWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "NovaAsk", intent: NovaAskIntent.self, provider: NovaAskProvider()) { entry in
      NovaAskView(entry: entry)
    }
    .configurationDisplayName(NovaCopy.current.ask(NovaSnapshot.load().assistant))
    .description(NovaCopy.current.askDescription)
    .supportedFamilies([.systemSmall])
  }
}

// MARK: - Settings

private func resource(_ text: String) -> LocalizedStringResource { "\(text)" }

/// What the Days widget shows. Auto is what it always did: briefs first in
/// the morning, to-dos first the rest of the day.
enum NovaContent: String, AppEnum {
  case auto, todos, briefs

  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Show")
  static let caseDisplayRepresentations: [NovaContent: DisplayRepresentation] = [
    .auto: DisplayRepresentation(title: "Auto", subtitle: "Briefs in the morning, to-dos the rest of the day"),
    .todos: DisplayRepresentation(title: "To-dos"),
    .briefs: DisplayRepresentation(title: "Briefs"),
  ]
}

/// What a tap on the small Ask widget does.
enum NovaTap: String, AppEnum {
  case type, talk

  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tap to")
  static let caseDisplayRepresentations: [NovaTap: DisplayRepresentation] = [
    .type: DisplayRepresentation(title: "Type"),
    .talk: DisplayRepresentation(title: "Talk"),
  ]
}

/// A Space a widget may be pinned to; the empty id follows the open one.
struct NovaSpaceEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Space") }
  static var defaultQuery = NovaSpaceQuery()

  var id: String
  var name: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: resource(id.isEmpty ? NovaCopy.current.followCurrent : name))
  }

  static var followCurrent: NovaSpaceEntity { NovaSpaceEntity(id: "", name: "") }
}

struct NovaSpaceQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [NovaSpaceEntity] {
    all().filter { identifiers.contains($0.id) }
  }

  func suggestedEntities() async throws -> [NovaSpaceEntity] { all() }

  func defaultResult() async -> NovaSpaceEntity? { .followCurrent }

  private func all() -> [NovaSpaceEntity] {
    [.followCurrent] + NovaSnapshot.spaces().map { NovaSpaceEntity(id: $0.id, name: $0.name) }
  }
}

struct NovaDaysIntent: WidgetConfigurationIntent {
  static var title: LocalizedStringResource { "Days settings" }

  @Parameter(title: "Show", default: .auto) var content: NovaContent
  @Parameter(title: "Space") var space: NovaSpaceEntity?
}

struct NovaAskIntent: WidgetConfigurationIntent {
  static var title: LocalizedStringResource { "Ask settings" }

  @Parameter(title: "Tap to", default: .type) var tap: NovaTap
  @Parameter(title: "Space") var space: NovaSpaceEntity?
}

// MARK: - Data

struct NovaTodo: Decodable, Hashable {
  let id: String
  let title: String
  let due: String?
  /// Its reminder, epoch milliseconds.
  var remind: Double? = nil
}

/// The next scheduled task; [at] in epoch milliseconds.
struct NovaSchedule: Decodable, Hashable {
  let title: String
  let at: Double
  var date: Date { Date(timeIntervalSince1970: at / 1000) }
}

struct NovaGoal: Decodable, Hashable {
  let title: String
  let done: Int
  let total: Int
  let next: String?
}

struct NovaNews: Decodable, Hashable {
  let title: String
  let source: String?
  let at: Double?
}

/// What a widget shows when today has nothing, the first there is: the
/// latest day's briefs, the next scheduled task, goals, then the news.
enum NovaFallback {
  case past(day: String, briefs: [NovaBrief])
  case schedule(NovaSchedule)
  case goals([NovaGoal])
  case news([NovaNews])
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
  /// The name as the app's interface reads it; before the app wrote one, the default persona.
  var assistant: String = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "诺诺" : "Nova"
  var todos: [NovaTodo] = []
  var opening: NovaOpening?
  var briefs: [NovaBrief] = []
  /// The next scheduled tasks, soonest first.
  var schedules: [NovaSchedule] = []
  var goals: [NovaGoal] = []
  var news: [NovaNews] = []

  enum CodingKeys: String, CodingKey { case lang, assistant, todos, opening, briefs, schedules, goals, news }

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let lang = try? c.decode(String.self, forKey: .lang) { self.lang = lang }
    // The stored default reads as the default persona in the widget's language.
    if let name = try? c.decode(String.self, forKey: .assistant), !name.isEmpty { assistant = name == "NearSide" ? (lang == "zh" ? "诺诺" : "Nova") : name }
    todos = (try? c.decode([NovaTodo].self, forKey: .todos)) ?? []
    opening = try? c.decode(NovaOpening.self, forKey: .opening)
    briefs = (try? c.decode([NovaBrief].self, forKey: .briefs)) ?? []
    schedules = (try? c.decode([NovaSchedule].self, forKey: .schedules)) ?? []
    goals = (try? c.decode([NovaGoal].self, forKey: .goals)) ?? []
    news = (try? c.decode([NovaNews].self, forKey: .news)) ?? []
  }

  static var folder: URL? {
    guard let group = (Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String).flatMap({ $0.isEmpty ? nil : $0 }),
          let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    return base.appendingPathComponent("widgets", isDirectory: true)
  }

  /// The Space the app has open, if any.
  private static var current: String? {
    guard let file = folder?.appendingPathComponent("current"),
          let id = try? String(contentsOf: file, encoding: .utf8), !id.isEmpty else { return nil }
    return id
  }

  /// The Spaces a widget may be pinned to.
  static func spaces() -> [(id: String, name: String)] {
    guard let file = folder?.appendingPathComponent("spaces.json"),
          let data = try? Data(contentsOf: file),
          let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
    return list.compactMap { item in
      guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
      return (id, name)
    }
  }

  /// The Space a widget shows: the one it is pinned to while it has a
  /// snapshot, else the open one. A Space that is gone never shows an
  /// error on the home screen; the widget just follows the open one.
  static func resolve(_ pinned: String?) -> String? {
    if let pinned, !pinned.isEmpty,
       let file = folder?.appendingPathComponent("snapshot-\(pinned).json"),
       FileManager.default.fileExists(atPath: file.path) { return pinned }
    return current
  }

  static func load(space pinned: String? = nil) -> NovaSnapshot {
    guard let id = resolve(pinned),
          let file = folder?.appendingPathComponent("snapshot-\(id).json"),
          let data = try? Data(contentsOf: file),
          let snapshot = try? JSONDecoder().decode(NovaSnapshot.self, from: data) else { return NovaSnapshot() }
    return snapshot
  }

  static func avatar(space pinned: String? = nil) -> UIImage? {
    guard let id = resolve(pinned), let file = folder?.appendingPathComponent("avatar-\(id).png") else { return nil }
    return UIImage(contentsOfFile: file.path)
  }
}

/// One moment's view of the snapshot: today's part of it.
struct NovaEntry: TimelineEntry {
  let date: Date
  let snapshot: NovaSnapshot
  let avatar: UIImage?
  var content: NovaContent = .auto
  var talk = false
  /// The Space it shows; a tap opens that one.
  var space: String?

  var copy: NovaCopy { NovaCopy(lang: snapshot.lang) }
  var today: String { NovaEntry.dayKey(date) }

  static func dayKey(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  /// What leads: auto turns to the briefs in the morning, when there are
  /// any, and to the to-dos the rest of the day; with no to-dos, to today's
  /// briefs or opening whenever there are, before any fallback.
  var lead: NovaContent {
    switch content {
    case .todos, .briefs: return content
    case .auto:
      let hour = Calendar.current.component(.hour, from: date)
      if (5..<11).contains(hour) && !briefs.isEmpty { return .briefs }
      if !todos.isEmpty { return .todos }
      return opening != nil || !briefs.isEmpty ? .briefs : .todos
    }
  }

  /// The opening, unless only to-dos are chosen.
  var shownOpening: String? { content == .todos ? nil : opening }

  /// The small and Lock Screen widgets have room for one thing: the next
  /// to-do, or a brief when that is what is chosen or all there is today.
  var smallShowsBriefs: Bool { content == .briefs || content == .auto && next == nil && lead == .briefs }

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

  /// The latest earlier day with briefs, all of that day's.
  var pastBriefs: (day: String, briefs: [NovaBrief])? {
    guard let day = snapshot.briefs.map(\.day).filter({ $0 < today }).max() else { return nil }
    return (day, snapshot.briefs.filter { $0.day == day })
  }

  /// What stands in for an empty widget; nil when there is nothing at all.
  var fallback: NovaFallback? {
    if let past = pastBriefs { return .past(day: past.day, briefs: past.briefs) }
    if let schedule = snapshot.schedules.first(where: { $0.date > date }) { return .schedule(schedule) }
    if !snapshot.goals.isEmpty { return .goals(snapshot.goals) }
    if !snapshot.news.isEmpty { return .news(snapshot.news) }
    return nil
  }

  /// Where a tap on the fallback goes.
  var fallbackLink: URL {
    if case .news = fallback { return NovaLink.news(space) }
    return NovaLink.timeline(space)
  }

  static let placeholder = NovaEntry(date: Date(), snapshot: {
    var s = NovaSnapshot()
    let today = NovaEntry.dayKey(Date())
    s.todos = [NovaTodo(id: "1", title: s.lang == "zh" ? "交第四季度周报" : "Send the Q4 report", due: today)]
    return s
  }(), avatar: nil)
}

enum NovaTimelines {
  /// When what auto leads with changes: the morning starts at 5 and ends at
  /// 11, and a new day changes what "today" is. A calendar day, not 86,400 s:
  /// a 25-hour day would land on today's midnight. The app reloads the
  /// timelines whenever the snapshot changes, so nothing else needs polling.
  static func changes(after now: Date) -> [Date] {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: now)
    var dates: [Date] = []
    for offset in 0...1 {
      guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
      for hour in [5, 11] {
        if let at = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), at > now { dates.append(at) }
      }
    }
    dates.append(calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400))
    return dates.sorted()
  }

  static func timeline(space: String?, content: NovaContent, talk: Bool) -> Timeline<NovaEntry> {
    let now = Date()
    let snapshot = NovaSnapshot.load(space: space), avatar = NovaSnapshot.avatar(space: space)
    let shown = NovaSnapshot.resolve(space)
    // A reminder that passes leaves its row, and a scheduled task that
    // comes due gives way to the next. Only those before the last daily
    // change: the timeline reloads there, and a later one would delay that.
    let changes = changes(after: now)
    let horizon = changes.last ?? now
    let due = snapshot.todos.compactMap { $0.remind.map { Date(timeIntervalSince1970: $0 / 1000) } }
      + snapshot.schedules.map(\.date)
    let dates = [now] + Set(changes + due.filter { $0 > now && $0 < horizon }).sorted()
    return Timeline(entries: dates.map { NovaEntry(date: $0, snapshot: snapshot, avatar: avatar, content: content, talk: talk, space: shown) },
                    policy: .atEnd)
  }

  static func snapshot(space: String?, content: NovaContent, talk: Bool, preview: Bool) -> NovaEntry {
    let snapshot = NovaSnapshot.load(space: space)
    if preview && snapshot.todos.isEmpty { return .placeholder }
    return NovaEntry(date: Date(), snapshot: snapshot, avatar: NovaSnapshot.avatar(space: space), content: content, talk: talk,
                     space: NovaSnapshot.resolve(space))
  }
}

struct NovaDaysProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> NovaEntry { .placeholder }

  func snapshot(for configuration: NovaDaysIntent, in context: Context) async -> NovaEntry {
    NovaTimelines.snapshot(space: configuration.space?.id, content: configuration.content, talk: false, preview: context.isPreview)
  }

  func timeline(for configuration: NovaDaysIntent, in context: Context) async -> Timeline<NovaEntry> {
    NovaTimelines.timeline(space: configuration.space?.id, content: configuration.content, talk: false)
  }
}

struct NovaAskProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> NovaEntry { .placeholder }

  func snapshot(for configuration: NovaAskIntent, in context: Context) async -> NovaEntry {
    NovaTimelines.snapshot(space: configuration.space?.id, content: .auto, talk: configuration.tap == .talk, preview: context.isPreview)
  }

  func timeline(for configuration: NovaAskIntent, in context: Context) async -> Timeline<NovaEntry> {
    NovaTimelines.timeline(space: configuration.space?.id, content: .auto, talk: configuration.tap == .talk)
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

  /// A tap to [route] in [space], the Space the widget shows, so the app
  /// opens that one rather than whichever is open.
  static func url(_ route: String, space: String?) -> URL {
    let scheme = ((Bundle.main.object(forInfoDictionaryKey: "NovaAppScheme") as? String) ?? "nova").lowercased()
    var components = URLComponents()
    components.scheme = scheme
    components.host = route
    var items: [URLQueryItem] = []
    if let token { items.append(URLQueryItem(name: "k", value: token)) }
    if let space, !space.isEmpty { items.append(URLQueryItem(name: "s", value: space)) }
    if !items.isEmpty { components.queryItems = items }
    return components.url ?? URL(string: "nova://\(route)")!
  }
  static func timeline(_ space: String?) -> URL { url("timeline", space: space) }
  static func chat(_ space: String?) -> URL { url("chat", space: space) }
  static func voice(_ space: String?) -> URL { url("voice", space: space) }
  static func news(_ space: String?) -> URL { url("news", space: space) }
}

// MARK: - Copy

struct NovaCopy {
  let lang: String
  var zh: Bool { lang == "zh" }

  static var current: NovaCopy { NovaCopy(lang: NovaSnapshot.load().lang) }

  var todayName: String { zh ? "朝暮" : "Days" }
  var todayDescription: String { zh ? "今天要做的事和晨间简报。" : "What's on today, and the morning brief." }
  var askDescription: String { zh ? "一按就能开口。" : "One tap to start talking." }
  var eyebrow: String { zh ? "今天" : "Today" }
  var myPlans: String { zh ? "我的安排" : "My plans" }
  var free: String { zh ? "今天没有安排，难得轻松" : "A free day today" }
  var allDone: String { zh ? "待办都完成了" : "All done" }
  var noBriefs: String { zh ? "今天还没有简报" : "No briefs yet today" }
  var followCurrent: String { zh ? "跟随当前" : "Follow current" }
  var nothingToday: String { zh ? "今天没有待办" : "No to-dos today" }
  var latestBriefs: String { zh ? "最近简报" : "Latest briefs" }
  var upNext: String { zh ? "接下来" : "Up next" }
  var goalsLabel: String { zh ? "目标" : "Goals" }
  var newsLabel: String { zh ? "资讯" : "News" }
  func briefsOf(_ day: String) -> String { zh ? "\(day)的简报" : "\(day)'s briefs" }
  func dayBriefs(_ day: String, _ n: Int) -> String { zh ? "\(day) \(n) 条简报" : "\(n) \(n == 1 ? "brief" : "briefs") · \(day)" }
  func moreGoals(_ n: Int) -> String { zh ? "还有 \(n) 个目标" : "\(n) more \(n == 1 ? "goal" : "goals")" }
  func nextStep(_ step: String) -> String { zh ? "下一步：\(step)" : "Next: \(step)" }

  /// An earlier day as a label: yesterday, else its date.
  func dayLabel(_ day: String, today: Date) -> String {
    guard let date = NovaCopy.parse(day) else { return day }
    let cal = Calendar.current
    if cal.dateComponents([.day], from: date, to: cal.startOfDay(for: today)).day == 1 { return zh ? "昨天" : "Yesterday" }
    let f = DateFormatter()
    f.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
    f.setLocalizedDateFormatFromTemplate("MMMd")
    return f.string(from: date)
  }

  /// A moment as "今天 15:00", "明天 8:00" or "12月20日 8:00".
  func when(_ at: Date, now: Date) -> String {
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: at)).day ?? 0
    let t = DateFormatter()
    t.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
    t.setLocalizedDateFormatFromTemplate("jmm")
    let clock = t.string(from: at)
    switch days {
    case 0: return zh ? "今天 \(clock)" : "Today \(clock)"
    case 1: return zh ? "明天 \(clock)" : "Tomorrow \(clock)"
    default:
      let f = DateFormatter()
      f.locale = t.locale
      f.setLocalizedDateFormatFromTemplate("MMMd")
      return "\(f.string(from: at)) \(clock)"
    }
  }

  /// A reminder's time beside its todo: the clock today, else the day.
  func remind(_ millis: Double?, now: Date) -> String? {
    guard let millis else { return nil }
    let at = Date(timeIntervalSince1970: millis / 1000)
    guard at > now else { return nil }
    if Calendar.current.isDate(at, inSameDayAs: now) {
      let t = DateFormatter()
      t.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
      t.setLocalizedDateFormatFromTemplate("jmm")
      return t.string(from: at)
    }
    return nil
  }

  /// "少数派 · 2 小时前"; either part may be missing.
  func newsLine(_ item: NovaNews, now: Date) -> String? {
    var parts: [String] = []
    if let source = item.source { parts.append(source) }
    if let at = item.at {
      let f = RelativeDateTimeFormatter()
      f.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
      f.unitsStyle = .short
      parts.append(f.localizedString(for: min(Date(timeIntervalSince1970: at / 1000), now), relativeTo: now))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  func ask(_ name: String) -> String { zh ? "问 \(name)" : "Ask \(name)" }
  func askTalk(_ name: String) -> String { zh ? "跟 \(name) 说话" : "Talk to \(name)" }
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
