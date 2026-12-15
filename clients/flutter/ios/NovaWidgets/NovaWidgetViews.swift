import SwiftUI
import UIKit
import WidgetKit

/// NearSide tokens, mirrored from clients/flutter/lib/ui/theme.dart (light, dark).
enum NovaColor {
  private static func p(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> Color {
    Color(UIColor { trait in
      let v = trait.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                     blue: CGFloat(v & 0xff) / 255, alpha: alpha)
    })
  }
  static let page = p(0xffffff, 0x0f1216)
  static let cell = p(0xf3f5f8, 0x171b21)
  static let inset = p(0xeef1f5, 0x1e232b)
  static let separator = p(0xdde2ea, 0x2a313b)
  static let text = p(0x1b2027, 0xe6e9ee)
  static let secondary = p(0x4f5863, 0xa7b0bc)
  static let tertiary = p(0x656e79, 0x8691a0)
  static let accent = p(0x2f62de, 0x6b9cff)
  static let onAccent = p(0xffffff, 0x0b1220)
  static let star = p(0xf29a1f, 0xf2a93b)
  static let amber = p(0x884d07, 0xf2a93b)
  static let ok = p(0x1e7a3a, 0x4cc27a)
  static let red = p(0xb42318, 0xff7b72)
  static let voice = p(0x5a5fd6, 0x818cf8)
  static let groundCool = p(0xe8f0f9, 0x162331)
  static let groundWarm = p(0xf7efe5, 0x231d25)
  /// Brief cards: white on the light ground, a cell in the dark.
  static let card = p(0xffffff, 0x171b21)

  static var ground: LinearGradient {
    LinearGradient(stops: [.init(color: groundCool, location: 0), .init(color: page, location: 0.55),
                           .init(color: groundWarm, location: 1.3)],
                   startPoint: .top, endPoint: .bottom)
  }

  static func kind(_ kind: String) -> Color {
    switch kind {
    case "attention": return red
    case "deadline": return amber
    case "progress": return ok
    default: return accent
    }
  }

  static func kindIcon(_ kind: String) -> String {
    switch kind {
    case "attention": return "exclamationmark.triangle"
    case "deadline": return "clock"
    case "progress": return "checkmark"
    default: return "lightbulb"
    }
  }
}

// MARK: - Pieces

private struct Eyebrow: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 11, weight: .bold)).kerning(0.4).foregroundStyle(NovaColor.accent)
  }
}

private struct MicDot: View {
  var size: CGFloat = 28
  var symbol = "mic.fill"
  var body: some View {
    Circle().fill(NovaColor.accent).frame(width: size, height: size)
      .overlay(Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(NovaColor.onAccent))
  }
}

/// The "Ask NearSide" pill: the words open the chat, the mic a voice call.
private struct AskPill: View {
  let placeholder: String
  let space: String?
  var body: some View {
    HStack(spacing: 8) {
      Link(destination: NovaLink.chat(space)) {
        Text(placeholder).font(.system(size: 13)).foregroundStyle(NovaColor.tertiary).lineLimit(1)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }
      Link(destination: NovaLink.voice(space)) { MicDot() }
    }
    .padding(.leading, 12).padding(.trailing, 4)
    .frame(height: 36)
    .background(Capsule().fill(NovaColor.inset))
  }
}

private struct TodoRow: View {
  let todo: NovaTodo
  let entry: NovaEntry
  var body: some View {
    let due = entry.copy.due(todo.due, today: entry.date)
    HStack(spacing: 8) {
      Circle().fill(due?.urgent == true ? NovaColor.star : NovaColor.accent).frame(width: 7, height: 7)
      Text(todo.title).font(.system(size: 13)).foregroundStyle(NovaColor.text).lineLimit(1)
      Spacer(minLength: 4)
      if let bell = entry.copy.remind(todo.remind, now: entry.date) {
        Label(bell, systemImage: "bell.fill").labelStyle(.titleAndIcon).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
      }
      if let due {
        Text(due.text).font(.system(size: 11, weight: due.urgent ? .semibold : .regular))
          .foregroundStyle(due.urgent ? NovaColor.amber : NovaColor.tertiary)
      }
    }
    .frame(height: 26)
  }
}

private struct TodoList: View {
  let todos: [NovaTodo]
  let entry: NovaEntry
  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(todos.enumerated()), id: \.element) { index, todo in
        if index > 0 { Rectangle().fill(NovaColor.separator).frame(height: 0.5) }
        TodoRow(todo: todo, entry: entry)
      }
    }
  }
}

private struct Avatar: View {
  let image: UIImage?
  let size: CGFloat
  var body: some View {
    Group {
      if let image { Image(uiImage: image).resizable().scaledToFill() }
      else { Circle().fill(NovaColor.inset).overlay(Image(systemName: "sparkles").font(.system(size: size * 0.4)).foregroundStyle(NovaColor.voice)) }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
  }
}

private struct BriefCard: View {
  let brief: NovaBrief
  var body: some View {
    let tint = NovaColor.kind(brief.kind)
    HStack(alignment: .top, spacing: 9) {
      RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.14)).frame(width: 22, height: 22)
        .overlay(Image(systemName: NovaColor.kindIcon(brief.kind)).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint))
      VStack(alignment: .leading, spacing: 2) {
        Text(brief.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
        if let detail = brief.detail {
          Text(detail).font(.system(size: 11)).foregroundStyle(NovaColor.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 12).fill(NovaColor.card))
  }
}

private struct Quote: View {
  let text: String
  var lines = 2
  var body: some View {
    HStack(alignment: .top, spacing: 7) {
      RoundedRectangle(cornerRadius: 2).fill(NovaColor.accent).frame(width: 3).padding(.vertical, 3)
      Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(lines)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// MARK: - Fallbacks

/// A fallback's heading: what it is, and for earlier briefs their day.
private struct FallbackLabel: View {
  let text: String
  var chip: String? = nil
  var body: some View {
    HStack(spacing: 5) {
      Text(text).font(.system(size: 11, weight: .bold)).kerning(0.3).foregroundStyle(NovaColor.tertiary)
      if let chip {
        Text(chip).font(.system(size: 10, weight: .semibold)).foregroundStyle(NovaColor.secondary)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(RoundedRectangle(cornerRadius: 6).fill(NovaColor.inset))
      }
    }
  }
}

private struct ScheduleCard: View {
  let schedule: NovaSchedule
  let entry: NovaEntry
  var body: some View {
    HStack(alignment: .top, spacing: 9) {
      RoundedRectangle(cornerRadius: 7).fill(NovaColor.voice.opacity(0.14)).frame(width: 22, height: 22)
        .overlay(Image(systemName: "alarm").font(.system(size: 11, weight: .semibold)).foregroundStyle(NovaColor.voice))
      VStack(alignment: .leading, spacing: 2) {
        Text(schedule.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
        Text(entry.copy.when(schedule.date, now: entry.date)).font(.system(size: 11)).foregroundStyle(NovaColor.secondary).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 12).fill(NovaColor.card))
  }
}

private struct GoalProgress: View {
  let goal: NovaGoal
  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(NovaColor.inset)
        Capsule().fill(NovaColor.ok).frame(width: geo.size.width * CGFloat(goal.done) / CGFloat(max(goal.total, 1)))
      }
    }
    .frame(height: 5)
  }
}

/// "2 / 5 · 下一步：…"; nil when the goal has neither.
private func goalLine(_ goal: NovaGoal, _ copy: NovaCopy) -> String? {
  var parts: [String] = []
  if goal.total > 0 { parts.append("\(goal.done) / \(goal.total)") }
  if let next = goal.next { parts.append(copy.nextStep(next)) }
  return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private struct GoalCard: View {
  let goal: NovaGoal
  let copy: NovaCopy
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(goal.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
      if goal.total > 0 { GoalProgress(goal: goal).padding(.top, 5) }
      if let line = goalLine(goal, copy) {
        Text(line).font(.system(size: 11)).foregroundStyle(NovaColor.secondary).lineLimit(1).padding(.top, 3)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 12).fill(NovaColor.card))
  }
}

private struct NewsCard: View {
  let item: NovaNews
  let entry: NovaEntry
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
      if let line = entry.copy.newsLine(item, now: entry.date) {
        Text(line).font(.system(size: 11)).foregroundStyle(NovaColor.secondary).lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 12).fill(NovaColor.card))
  }
}

/// A fallback as cards, for the medium widget's right side and the large
/// widget's body: [room] is how many cards fit.
private struct FallbackCards: View {
  let fallback: NovaFallback
  let entry: NovaEntry
  let room: Int

  var body: some View {
    let copy = entry.copy
    VStack(alignment: .leading, spacing: 6) {
      switch fallback {
      case let .past(day, briefs):
        FallbackLabel(text: copy.latestBriefs, chip: copy.dayLabel(day, today: entry.date))
        // Earlier days read a little quieter than today's.
        ForEach(Array(briefs.prefix(room)), id: \.self) { BriefCard(brief: $0).opacity(0.78) }
      case let .schedule(schedule):
        FallbackLabel(text: copy.upNext)
        ScheduleCard(schedule: schedule, entry: entry)
      case let .goals(goals):
        FallbackLabel(text: copy.goalsLabel)
        ForEach(Array(goals.prefix(room)), id: \.self) { GoalCard(goal: $0, copy: copy) }
        if goals.count > room {
          Text(copy.moreGoals(goals.count - room)).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
        }
      case let .news(items):
        FallbackLabel(text: copy.newsLabel)
        ForEach(Array(items.prefix(room)), id: \.self) { NewsCard(item: $0, entry: entry) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

/// A fallback in the small widget: one item under its label.
private struct SmallFallback: View {
  let fallback: NovaFallback
  let entry: NovaEntry

  var body: some View {
    let copy = entry.copy
    VStack(alignment: .leading, spacing: 0) {
      switch fallback {
      case let .past(day, briefs):
        let label = copy.dayLabel(day, today: entry.date)
        FallbackLabel(text: label)
        if let brief = briefs.first {
          HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 1.5).fill(NovaColor.kind(brief.kind)).frame(width: 3)
            Text(brief.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(3)
          }
          .fixedSize(horizontal: false, vertical: true)
          .opacity(0.85)
          .padding(.top, 4)
        }
        Spacer(minLength: 0)
        if briefs.count > 1 {
          Text(copy.dayBriefs(label, briefs.count)).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
        }
      case let .schedule(schedule):
        FallbackLabel(text: copy.upNext)
        HStack(spacing: 9) {
          RoundedRectangle(cornerRadius: 1.5).fill(NovaColor.voice).frame(width: 3)
          VStack(alignment: .leading, spacing: 2) {
            Text(copy.when(schedule.date, now: entry.date)).font(.system(size: 11, weight: .semibold)).foregroundStyle(NovaColor.voice)
            Text(schedule.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(2)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 4)
        Spacer(minLength: 0)
      case let .goals(goals):
        let goal = goals[0]
        FallbackLabel(text: copy.goalsLabel)
        Text(goal.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(2).padding(.top, 4)
        if goal.total > 0 { GoalProgress(goal: goal).padding(.top, 5) }
        if let line = goalLine(goal, copy) {
          Text(line).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary).lineLimit(2).padding(.top, 4)
        }
        Spacer(minLength: 0)
      case let .news(items):
        FallbackLabel(text: copy.newsLabel)
        Text(items[0].title).font(.system(size: 14, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(3).padding(.top, 4)
        Spacer(minLength: 0)
        if let line = copy.newsLine(items[0], now: entry.date) {
          Text(line).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary).lineLimit(1)
        }
      }
    }
    .padding(.top, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// A fallback on the Lock Screen: a short heading and one title.
private struct LockFallback: View {
  let fallback: NovaFallback
  let entry: NovaEntry

  var body: some View {
    let copy = entry.copy
    let (head, title): (String, String) = switch fallback {
    case let .past(day, briefs): (copy.briefsOf(copy.dayLabel(day, today: entry.date)), briefs.first?.title ?? "")
    case let .schedule(schedule): (copy.when(schedule.date, now: entry.date), schedule.title)
    case let .goals(goals): (goals[0].total > 0 ? "\(copy.goalsLabel) · \(goals[0].done) / \(goals[0].total)" : copy.goalsLabel, goals[0].title)
    case let .news(items): (copy.newsLabel, items[0].title)
    }
    Text(head).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(2).privacySensitive()
  }
}

// MARK: - Today

struct NovaTodayView: View {
  let entry: NovaEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      switch family {
      case .systemMedium: medium
      case .systemLarge: large
      case .accessoryRectangular: lock
      default: small
      }
    }
    // A small widget is one tap target and ignores Link: an empty one asks
    // for plans, so it opens the chat. One showing briefs has no to-do to ask.
    .widgetURL(smallLink)
    .containerBackground(for: .widget) {
      if family == .accessoryRectangular { AccessoryWidgetBackground() } else { NovaColor.ground }
    }
  }

  private var copy: NovaCopy { entry.copy }
  private var name: String { entry.snapshot.assistant }

  /// The small widget's one link: what it shows, or the chat when it only
  /// asks for plans.
  private var smallLink: URL {
    guard family == .systemSmall || family == .accessoryRectangular else { return NovaLink.timeline(entry.space) }
    let showsToday = entry.smallShowsBriefs ? !entry.briefs.isEmpty || entry.opening != nil : entry.next != nil
    if showsToday { return NovaLink.timeline(entry.space) }
    if entry.fallback != nil { return entry.fallbackLink }
    return entry.smallShowsBriefs ? NovaLink.timeline(entry.space) : NovaLink.chat(entry.space)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 3) {
      Eyebrow(text: copy.eyebrow)
      Text(copy.date(entry.date)).font(.system(size: 19, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
    }
  }

  /// The one line a small widget has: the day's first brief, or its opening.
  private var smallBrief: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if let brief = entry.briefs.first {
        let tint = NovaColor.kind(brief.kind)
        HStack(spacing: 9) {
          RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3)
          Text(brief.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 14)
        Spacer(minLength: 0)
        if entry.briefs.count > 1 {
          Text(copy.briefsCount(0, entry.briefs.count)).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
        }
      } else if entry.opening == nil, let fallback = entry.fallback {
        SmallFallback(fallback: fallback, entry: entry)
      } else {
        Text(entry.opening ?? copy.noBriefs).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).lineLimit(3).padding(.top, 14)
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder private var small: some View {
    if entry.smallShowsBriefs { smallBrief } else { smallTodo }
  }

  private var smallTodo: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if let next = entry.next {
        let label = copy.nextLabel(next.due, today: entry.date)
        let bell = copy.remind(next.remind, now: entry.date).map { " · 🔔 \($0)" } ?? ""
        HStack(spacing: 9) {
          RoundedRectangle(cornerRadius: 1.5).fill(label.urgent ? NovaColor.star : NovaColor.accent).frame(width: 3)
          VStack(alignment: .leading, spacing: 2) {
            Text(label.text + bell).font(.system(size: 11, weight: .semibold)).foregroundStyle(label.urgent ? NovaColor.amber : NovaColor.accent)
            Text(next.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(2)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 14)
        Spacer(minLength: 0)
        if entry.moreToday > 0 {
          Text(copy.more(entry.moreToday)).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
        }
      } else if let fallback = entry.fallback {
        SmallFallback(fallback: fallback, entry: entry)
      } else {
        Text(copy.free).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).lineLimit(2).padding(.top, 14)
        Spacer(minLength: 0)
        Text(copy.tellPlans(name)).font(.system(size: 11, weight: .semibold)).foregroundStyle(NovaColor.accent)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// What an empty widget says: with nothing chosen, as it always did; with
  /// one kind chosen, that kind is what is missing.
  private var nothing: String {
    switch entry.content {
    case .todos: return copy.allDone
    case .briefs: return entry.opening ?? copy.noBriefs
    case .auto: return entry.opening ?? copy.free
    }
  }

  private var medium: some View {
    let briefsLead = entry.lead == .briefs
    return Group {
      if briefsLead ? entry.briefs.isEmpty : entry.todos.isEmpty, let fallback = entry.fallback {
        HStack(alignment: .top, spacing: 14) {
          VStack(alignment: .leading, spacing: 0) {
            Eyebrow(text: copy.eyebrow)
            Text(copy.date(entry.date)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1).padding(.top, 3)
            Text(entry.shownOpening ?? fallbackLine(fallback)).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).lineLimit(3).padding(.top, 6)
            Spacer(minLength: 0)
            AskPill(placeholder: copy.ask(name), space: entry.space)
          }
          .frame(width: 122)
          Link(destination: entry.fallbackLink) {
            FallbackCards(fallback: fallback, entry: entry, room: fallbackRoom(fallback, medium: true))
          }
        }
      } else if briefsLead ? entry.briefs.isEmpty : entry.todos.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Eyebrow(text: copy.eyebrow)
          Text(copy.date(entry.date)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).padding(.top, 3)
          Text(nothing).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).lineLimit(2).padding(.top, 8)
          Spacer(minLength: 0)
          AskPill(placeholder: copy.tellToday(name), space: entry.space)
        }
      } else {
        HStack(alignment: .top, spacing: 14) {
          VStack(alignment: .leading, spacing: 0) {
            Eyebrow(text: copy.eyebrow)
            Text(copy.date(entry.date)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1).padding(.top, 3)
            if let line = mediumLine {
              Text(line).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).lineLimit(3).padding(.top, 6)
            }
            Spacer(minLength: 0)
            AskPill(placeholder: copy.ask(name), space: entry.space)
          }
          .frame(width: 122)
          if briefsLead {
            VStack(spacing: 6) { ForEach(Array(entry.briefs.prefix(3)), id: \.self) { BriefCard(brief: $0) } }
              .frame(maxWidth: .infinity, alignment: .top)
          } else {
            TodoList(todos: Array(entry.todos.prefix(4)), entry: entry)
              .frame(maxWidth: .infinity, alignment: .top)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// The line under the date beside a fallback: what today lacks.
  private func fallbackLine(_ fallback: NovaFallback) -> String {
    if entry.content == .todos { return copy.allDone }
    if case .past = fallback { return copy.noBriefs }
    return copy.nothingToday
  }

  /// How many cards of [fallback] fit.
  private func fallbackRoom(_ fallback: NovaFallback, medium: Bool) -> Int {
    switch fallback {
    case .past, .news: return medium ? 2 : 3
    case .goals: return medium ? 1 : 2
    case .schedule: return 1
    }
  }

  /// The line under the date: the opening where briefs are shown, else a
  /// count of what is shown.
  private var mediumLine: String? {
    switch entry.content {
    case .todos:
      let text = copy.briefsCount(entry.dueNow.count, 0)
      return text.isEmpty ? nil : text
    case .briefs:
      return entry.opening ?? summary
    case .auto:
      return entry.opening ?? summary
    }
  }

  private var summary: String? {
    let text = copy.briefsCount(entry.content == .briefs ? 0 : entry.dueNow.count, entry.briefs.count)
    return text.isEmpty ? nil : text
  }

  private var large: some View {
    let content = entry.content
    let briefs = content == .todos ? [] : Array(entry.briefs.prefix(content == .briefs ? 4 : 2))
    let opening = content == .todos ? nil : entry.opening
    let room = content == .todos ? 8 : max(2, 6 - briefs.count * 2 - (opening == nil ? 0 : 1))
    let todos = content == .briefs ? [] : Array(entry.todos.prefix(room))
    let todosFirst = entry.lead == .todos
    let fallback = entry.fallback
    let briefBlock = VStack(alignment: .leading, spacing: 0) {
      if let opening { Quote(text: opening).padding(.top, 10) }
      if !briefs.isEmpty {
        VStack(spacing: 6) { ForEach(briefs, id: \.self) { BriefCard(brief: $0) } }.padding(.top, 10)
      }
    }
    let todoBlock = VStack(alignment: .leading, spacing: 0) {
      if !todos.isEmpty {
        Text(copy.myPlans).font(.system(size: 11, weight: .bold)).kerning(0.3).foregroundStyle(NovaColor.tertiary)
          .padding(.top, 10).padding(.bottom, 2)
        TodoList(todos: todos, entry: entry)
      }
    }
    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        header
        Spacer()
        Avatar(image: entry.avatar, size: 24)
      }
      if content == .auto, let summary, entry.opening == nil {
        Text(summary).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).padding(.top, 3)
      }
      if todosFirst { todoBlock; briefBlock } else { briefBlock; todoBlock }
      if todos.isEmpty && briefs.isEmpty, let fallback {
        if opening == nil {
          Text(fallbackLine(fallback)).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).padding(.top, 3)
        }
        Link(destination: entry.fallbackLink) {
          FallbackCards(fallback: fallback, entry: entry, room: fallbackRoom(fallback, medium: false))
        }
        .padding(.top, 10)
      } else if todos.isEmpty && briefs.isEmpty && opening == nil {
        Text(nothing).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).padding(.top, 12)
      }
      Spacer(minLength: 8)
      AskPill(placeholder: entry.empty && fallback == nil ? copy.tellToday(name) : copy.ask(name), space: entry.space)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var lock: some View {
    VStack(alignment: .leading, spacing: 1) {
      if entry.smallShowsBriefs, entry.briefs.isEmpty, entry.opening == nil, let fallback = entry.fallback {
        LockFallback(fallback: fallback, entry: entry)
      } else if entry.smallShowsBriefs {
        Text(copy.date(entry.date)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        if let brief = entry.briefs.first {
          Text(brief.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).privacySensitive()
        } else if let opening = entry.opening {
          Text(opening).font(.system(size: 15, weight: .semibold)).lineLimit(2).privacySensitive()
        } else {
          Text(copy.noBriefs).font(.system(size: 15, weight: .semibold)).lineLimit(2)
        }
      } else if let next = entry.next {
        let label = copy.nextLabel(next.due, today: entry.date).text
        Text(entry.moreToday > 0 ? "\(label) · \(copy.more(entry.moreToday))" : label)
          .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
        // The Lock Screen shows to anyone holding the phone: the title is
        // redacted until it is unlocked.
        Text(next.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).privacySensitive()
      } else if let fallback = entry.fallback {
        LockFallback(fallback: fallback, entry: entry)
      } else {
        Text(copy.date(entry.date)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        Text(copy.free).font(.system(size: 15, weight: .semibold)).lineLimit(2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Ask

struct NovaAskView: View {
  let entry: NovaEntry

  var body: some View {
    let name = entry.snapshot.assistant
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .bottomTrailing) {
        Avatar(image: entry.avatar, size: 44)
        Circle().fill(NovaColor.voice).frame(width: 10, height: 10)
          .overlay(Circle().stroke(NovaColor.page, lineWidth: 2))
      }
      Text(entry.opening ?? entry.copy.askFallback)
        .font(.system(size: 13, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(2)
        .padding(.top, 10)
      Spacer(minLength: 0)
      HStack {
        Text(entry.talk ? entry.copy.askTalk(name) : entry.copy.ask(name))
          .font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
        Spacer(minLength: 4)
        MicDot(symbol: entry.talk ? "mic.fill" : "square.and.pencil")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // A small widget takes one link: the chat ready to type, or, when set
    // to talk, a voice call.
    .widgetURL(entry.talk ? NovaLink.voice(entry.space) : NovaLink.chat(entry.space))
    .containerBackground(NovaColor.ground, for: .widget)
  }
}
