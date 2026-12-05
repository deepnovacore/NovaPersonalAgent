import SwiftUI
import UIKit
import WidgetKit

/// Nova tokens, mirrored from clients/flutter/lib/ui/theme.dart (light, dark).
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
  var body: some View {
    Circle().fill(NovaColor.accent).frame(width: size, height: size)
      .overlay(Image(systemName: "mic.fill").font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(NovaColor.onAccent))
  }
}

/// The "Ask Nova" pill: the words open the chat, the mic a voice call.
private struct AskPill: View {
  let placeholder: String
  var body: some View {
    HStack(spacing: 8) {
      Link(destination: NovaLink.chat) {
        Text(placeholder).font(.system(size: 13)).foregroundStyle(NovaColor.tertiary).lineLimit(1)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }
      Link(destination: NovaLink.voice) { MicDot() }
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
    // for plans, so it opens the chat.
    .widgetURL(family == .systemSmall && entry.next == nil ? NovaLink.chat : NovaLink.timeline)
    .containerBackground(for: .widget) {
      if family == .accessoryRectangular { AccessoryWidgetBackground() } else { NovaColor.ground }
    }
  }

  private var copy: NovaCopy { entry.copy }
  private var name: String { entry.snapshot.assistant }

  private var header: some View {
    VStack(alignment: .leading, spacing: 3) {
      Eyebrow(text: copy.eyebrow)
      Text(copy.date(entry.date)).font(.system(size: 19, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
    }
  }

  private var small: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if let next = entry.next {
        let label = copy.nextLabel(next.due, today: entry.date)
        HStack(spacing: 9) {
          RoundedRectangle(cornerRadius: 1.5).fill(label.urgent ? NovaColor.star : NovaColor.accent).frame(width: 3)
          VStack(alignment: .leading, spacing: 2) {
            Text(label.text).font(.system(size: 11, weight: .semibold)).foregroundStyle(label.urgent ? NovaColor.amber : NovaColor.accent)
            Text(next.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(2)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 14)
        Spacer(minLength: 0)
        if entry.moreToday > 0 {
          Text(copy.more(entry.moreToday)).font(.system(size: 11)).foregroundStyle(NovaColor.tertiary)
        }
      } else {
        Text(copy.free).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).lineLimit(2).padding(.top, 14)
        Spacer(minLength: 0)
        Text(copy.tellPlans(name)).font(.system(size: 11, weight: .semibold)).foregroundStyle(NovaColor.accent)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var medium: some View {
    Group {
      if entry.todos.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Eyebrow(text: copy.eyebrow)
          Text(copy.date(entry.date)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).padding(.top, 3)
          Text(entry.opening ?? copy.free).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).lineLimit(2).padding(.top, 8)
          Spacer(minLength: 0)
          AskPill(placeholder: copy.tellToday(name))
        }
      } else {
        HStack(alignment: .top, spacing: 14) {
          VStack(alignment: .leading, spacing: 0) {
            Eyebrow(text: copy.eyebrow)
            Text(copy.date(entry.date)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1).padding(.top, 3)
            if let line = entry.opening ?? summary {
              Text(line).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).lineLimit(3).padding(.top, 6)
            }
            Spacer(minLength: 0)
            AskPill(placeholder: copy.ask(name))
          }
          .frame(width: 122)
          TodoList(todos: Array(entry.todos.prefix(4)), entry: entry)
            .frame(maxWidth: .infinity, alignment: .top)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var summary: String? {
    let text = copy.briefsCount(entry.dueNow.count, entry.briefs.count)
    return text.isEmpty ? nil : text
  }

  private var large: some View {
    let briefs = Array(entry.briefs.prefix(2))
    let room = 6 - briefs.count * 2 - (entry.opening == nil ? 0 : 1)
    let todos = Array(entry.todos.prefix(max(2, room)))
    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        header
        Spacer()
        Avatar(image: entry.avatar, size: 24)
      }
      if let summary, entry.opening == nil {
        Text(summary).font(.system(size: 12)).foregroundStyle(NovaColor.secondary).padding(.top, 3)
      }
      if let opening = entry.opening { Quote(text: opening).padding(.top, 10) }
      if !briefs.isEmpty {
        VStack(spacing: 6) { ForEach(briefs, id: \.self) { BriefCard(brief: $0) } }.padding(.top, 10)
      }
      if todos.isEmpty {
        if briefs.isEmpty {
          Text(copy.free).font(.system(size: 13)).foregroundStyle(NovaColor.secondary).padding(.top, 12)
        }
      } else {
        Text(copy.myPlans).font(.system(size: 11, weight: .bold)).kerning(0.3).foregroundStyle(NovaColor.tertiary)
          .padding(.top, 10).padding(.bottom, 2)
        TodoList(todos: todos, entry: entry)
      }
      Spacer(minLength: 8)
      AskPill(placeholder: entry.empty ? copy.tellToday(name) : copy.ask(name))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var lock: some View {
    VStack(alignment: .leading, spacing: 1) {
      if let next = entry.next {
        let label = copy.nextLabel(next.due, today: entry.date).text
        Text(entry.moreToday > 0 ? "\(label) · \(copy.more(entry.moreToday))" : label)
          .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
        // The Lock Screen shows to anyone holding the phone: the title is
        // redacted until it is unlocked.
        Text(next.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).privacySensitive()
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
        Text(entry.copy.ask(name)).font(.system(size: 15, weight: .semibold)).foregroundStyle(NovaColor.text).lineLimit(1)
        Spacer(minLength: 4)
        MicDot()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // A small widget takes one link: the chat, ready to type.
    .widgetURL(NovaLink.chat)
    .containerBackground(NovaColor.ground, for: .widget)
  }
}
