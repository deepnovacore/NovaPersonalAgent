import Foundation
import MusicKit
import UIKit

/// A system error as text the model and the user can act on: its type, the
/// MusicKit case or Apple Music API status where there is one, and the
/// system's own description. A missing MusicKit App Service on the App ID
/// shows up here as a developer-token failure.
enum NativeErrorText {
  static func describe(_ error: Error) -> String {
    let type = String(describing: Swift.type(of: error))
    let said = error.localizedDescription
    switch error {
    case let e as MusicDataRequest.Error:
      return "MusicDataRequest.Error status=\(e.status) code=\(e.code) title=\(e.title) detail=\(e.detailText)"
    case let e as MusicTokenRequestError:
      return "MusicTokenRequestError.\(e): \(said)"
    case let e as MusicSubscription.Error:
      return "MusicSubscription.Error.\(e): \(said)"
    default:
      let ns = error as NSError
      return "\(type) (\(ns.domain) \(ns.code)): \(said)"
    }
  }
}

/// The Apple Music connector's native half: the user's own library, a
/// catalog search (needs an Apple Music subscription to play) and the
/// system player. Items are named by ids of the form `library:song:<id>`,
/// `library:album:<id>`, `library:playlist:<id>` or `catalog:song:<id>`;
/// the two sources are never mixed.
@MainActor enum NovaMusic {
  /// The permission row's status, in the shared vocabulary.
  static var status: String {
    switch MusicAuthorization.currentStatus {
    case .notDetermined: return "not_determined"
    case .authorized: return "granted"
    case .restricted: return "restricted"
    default: return "denied"
    }
  }

  /// Connect: asks once, through the shared one-at-a-time prompts.
  static func request() async {
    guard MusicAuthorization.currentStatus == .notDetermined else { return }
    _ = await NovaPermissionPrompts.shared.prompt("music") {
      guard MusicAuthorization.currentStatus == .notDetermined else { return status == "granted" }
      return await MusicAuthorization.request() == .authorized
    }
  }

  static func run(_ tool: String, _ input: [String: Any]) async throws -> [String: Any] {
    // Opening the Music app needs no MusicKit access.
    if tool == "open" { return try open() }
    guard status == "granted" else {
      throw LocalAgentError("music_not_authorized", detail: "MusicAuthorization.Status.\(MusicAuthorization.currentStatus)")
    }
    switch tool {
    case "library": return try await library(input)
    case "catalog_search": return try await catalogSearch(input)
    case "state": return state()
    case "play": return try await play(input)
    case "pause":
      SystemMusicPlayer.shared.pause()
      return state()
    case "seek":
      guard let seconds = (input["seconds"] as? NSNumber)?.doubleValue, seconds.isFinite, seconds >= 0, seconds <= 86_400 else {
        throw LocalAgentError("invalid_seconds")
      }
      SystemMusicPlayer.shared.playbackTime = seconds
      return state()
    default: throw LocalAgentError("unsupported_command")
    }
  }

  private static func bounded(_ input: [String: Any], _ key: String, default fallback: Int, max: Int) -> Int {
    min(max, Swift.max(key == "offset" ? 0 : 1, (input[key] as? NSNumber)?.intValue ?? fallback))
  }

  private static func library(_ input: [String: Any]) async throws -> [String: Any] {
    let query = (input["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard query.count <= 200 else { throw LocalAgentError("invalid_query") }
    let limit = bounded(input, "limit", default: 20, max: 50), offset = bounded(input, "offset", default: 0, max: 10_000)
    switch input["kind"] as? String ?? "songs" {
    case "songs":
      var request = MusicLibraryRequest<Song>()
      request.limit = limit; request.offset = offset
      if !query.isEmpty { request.filter(text: query) }
      let rows = try await request.response().items
      return ["kind": "songs", "items": rows.map { ["id": "library:song:\($0.id.rawValue)", "title": $0.title, "artist": $0.artistName, "album": $0.albumTitle ?? ""] }]
    case "albums":
      var request = MusicLibraryRequest<Album>()
      request.limit = limit; request.offset = offset
      if !query.isEmpty { request.filter(text: query) }
      let rows = try await request.response().items
      return ["kind": "albums", "items": rows.map { ["id": "library:album:\($0.id.rawValue)", "title": $0.title, "artist": $0.artistName] }]
    case "playlists":
      var request = MusicLibraryRequest<Playlist>()
      request.limit = limit; request.offset = offset
      if !query.isEmpty { request.filter(text: query) }
      let rows = try await request.response().items
      return ["kind": "playlists", "items": rows.map { ["id": "library:playlist:\($0.id.rawValue)", "title": $0.name] }]
    default: throw LocalAgentError("invalid_kind")
    }
  }

  private static func catalogSearch(_ input: [String: Any]) async throws -> [String: Any] {
    guard let query = (input["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !query.isEmpty, query.count <= 200 else { throw LocalAgentError("invalid_query") }
    // Searching needs no subscription, only playing does: search anyway and
    // say alongside whether the results can play. A failed check is not a
    // reason to skip the search either.
    var subscription: MusicSubscription?
    var subscriptionError: String?
    do { subscription = try await MusicSubscription.current } catch {
      subscriptionError = NativeErrorText.describe(error)
    }
    var request = MusicCatalogSearchRequest(term: query, types: [Song.self])
    request.limit = bounded(input, "limit", default: 10, max: 20)
    let songs: MusicItemCollection<Song>
    do { songs = try await request.response().songs } catch {
      throw LocalAgentError("music_catalog_search_failed", detail: NativeErrorText.describe(error))
    }
    var reply: [String: Any] = [
      "items": songs.map { ["id": "catalog:song:\($0.id.rawValue)", "title": $0.title, "artist": $0.artistName, "album": $0.albumTitle ?? ""] },
    ]
    if let subscription {
      reply["subscribed"] = subscription.canPlayCatalogContent
      if !subscription.canPlayCatalogContent { reply["can_become_subscriber"] = subscription.canBecomeSubscriber }
    } else if let subscriptionError {
      reply["subscription_unknown"] = subscriptionError
    }
    return reply
  }

  /// Hands over to the Music app; NearSide goes to the background. The reply
  /// says the hand-off was requested, not that Music is showing.
  private static func open() throws -> [String: Any] {
    guard UIApplication.shared.applicationState == .active else { throw LocalAgentError("foreground_required") }
    guard let url = URL(string: "music://") else { throw LocalAgentError("unsupported_command") }
    // A moment later, so the reply reaches the chat before NearSide leaves.
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 200_000_000)
      UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
    return ["status": "handoff_requested"]
  }

  static func state() -> [String: Any] {
    let player = SystemMusicPlayer.shared
    var row: [String: Any] = [
      "status": "\(player.state.playbackStatus)",
    ]
    // Nothing queued or stopped: playbackTime can be NaN, which Int() traps on.
    let time = player.playbackTime
    if time.isFinite { row["position_s"] = Int(time.rounded()) }
    if let entry = player.queue.currentEntry {
      row["title"] = entry.title
      if let subtitle = entry.subtitle { row["subtitle"] = subtitle }
    }
    return row
  }

  private static func play(_ input: [String: Any]) async throws -> [String: Any] {
    guard let id = input["item_id"] as? String else { throw LocalAgentError("invalid_item_id") }
    let parts = id.split(separator: ":", maxSplits: 2).map(String.init)
    guard parts.count == 3, !parts[2].isEmpty else { throw LocalAgentError("invalid_item_id") }
    let itemID = MusicItemID(parts[2]), player = SystemMusicPlayer.shared
    switch (parts[0], parts[1]) {
    case ("library", "song"):
      var request = MusicLibraryRequest<Song>()
      request.filter(matching: \.id, equalTo: itemID)
      guard let item = try await request.response().items.first else { throw LocalAgentError("item_not_found") }
      player.queue = SystemMusicPlayer.Queue(for: [item])
    case ("library", "album"):
      var request = MusicLibraryRequest<Album>()
      request.filter(matching: \.id, equalTo: itemID)
      guard let item = try await request.response().items.first else { throw LocalAgentError("item_not_found") }
      player.queue = SystemMusicPlayer.Queue(for: [item])
    case ("library", "playlist"):
      var request = MusicLibraryRequest<Playlist>()
      request.filter(matching: \.id, equalTo: itemID)
      guard let item = try await request.response().items.first else { throw LocalAgentError("item_not_found") }
      player.queue = SystemMusicPlayer.Queue(for: [item])
    case ("catalog", "song"):
      let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: itemID)
      guard let item = try await request.response().items.first else { throw LocalAgentError("item_not_found") }
      player.queue = SystemMusicPlayer.Queue(for: [item])
    default: throw LocalAgentError("invalid_item_id")
    }
    try await player.play()
    // A request sent is not sound: wait briefly to see it actually playing.
    for _ in 0..<15 {
      if player.state.playbackStatus == .playing { return state().merging(["started": true]) { $1 } }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return state().merging(["started": false]) { $1 }
  }
}
