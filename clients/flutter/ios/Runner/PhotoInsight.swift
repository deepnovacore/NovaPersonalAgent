import AVFoundation
import CoreLocation
import Flutter
import Foundation
import Photos
import PhotosUI
import UIKit
import Vision

/// Tags the photo library on this phone with the system's own Vision models.
/// Nothing here is sent anywhere: pixels, thumbnails and coordinates stay in
/// this process. Dart receives per-asset dates, scene labels, a place name and
/// people and pet counts, and nothing else. The one request that leaves the
/// phone is the optional reverse geocode, which sends a coordinate to Apple.
///
/// Never prompts: access is asked for by the permission coordinator.
final class PhotoInsight: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
  static let shared = PhotoInsight()
  private var channel: FlutterMethodChannel?
  /// Place names by coordinate rounded to ~1 km, for this process only.
  private var places: [String: String] = [:]
  private let placesLock = NSLock()
  private let geocoder = CLGeocoder()
  private var observing = false
  /// Off the moment the user turns place names off, even mid-batch. Kept per
  /// indexer (one per Space), so one Space's switch never decides another's,
  /// and a batch from an old indexer never borrows a new one's permission.
  private var placesAllowed: [String: Bool] = [:]

  /// Selection changed in the limited picker, or photos added or removed:
  /// Dart reconciles with a new run.
  func photoLibraryDidChange(_ changeInstance: PHChange) {
    DispatchQueue.main.async { self.channel?.invokeMethod("changed", arguments: nil) }
  }

  /// Registered only once access exists, so it never prompts.
  private func observe() {
    guard !observing, readable else { return }
    observing = true
    PHPhotoLibrary.shared().register(self)
  }

  func install(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "nova/photo_insight/v1", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else { reply(FlutterError(code: "photo_insight_unavailable", message: nil, details: nil)); return }
      let input = call.arguments as? [String: Any] ?? [:]
      Task {
        do { reply(try await self.command(call.method, input)) } catch {
          reply(FlutterError(code: (error as? PhotoInsightError)?.code ?? "photo_insight_failed", message: nil, details: nil))
        }
      }
    }
  }

  // MARK: Access and device conditions

  static func access() -> String {
    switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    case .authorized: return "granted"
    case .limited: return "limited"
    case .notDetermined: return "not_determined"
    case .restricted: return "restricted"
    default: return "denied"
    }
  }

  /// The permission row: limited access is access, its scope is told apart
  /// by [access].
  static func permissionStatus() -> String {
    let value = access()
    return value == "limited" ? "granted" : value
  }

  /// Asks only while still undecided, through the shared one-at-a-time prompts.
  @MainActor static func request() async {
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined else { return }
    _ = await NovaPermissionPrompts.shared.prompt("photos") {
      let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      return status == .authorized || status == .limited
    }
  }

  /// Why indexing should stop now, or nil to go on.
  static func pauseReason() -> String? {
    if ProcessInfo.processInfo.isLowPowerModeEnabled { return "low_power" }
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical: return "thermal"
    default: return nil
    }
  }

  static func thermalName() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
  }

  private var readable: Bool { ["granted", "limited"].contains(Self.access()) }

  // MARK: Commands

  private func command(_ method: String, _ input: [String: Any]) async throws -> Any {
    switch method {
    case "places":
      let owner = input["owner"] as? String ?? ""
      placesLock.withLock { placesAllowed[owner] = input["allowed"] as? Bool != false }
      return true
    case "status":
      observe()
      return ["access": Self.access(), "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
              "thermal": Self.thermalName(), "pause": Self.pauseReason() as Any]
    case "pending":
      guard readable else { throw PhotoInsightError("photos_not_authorized") }
      let days = max(1, min(input["days"] as? Int ?? 90, 366))
      return pending(days: days, token: input["token"] as? String)
    case "analyze":
      guard readable else { throw PhotoInsightError("photos_not_authorized") }
      let ids = (input["ids"] as? [String] ?? []).prefix(200)
      return await analyze(Array(ids), places: input["places"] as? Bool == true,
                           owner: input["owner"] as? String ?? "",
                           language: input["language"] as? String ?? "zh")
    case "openPhotos":
      return await MainActor.run { () -> Bool in
        guard let url = URL(string: "photos-redirect://") else { return false }
        UIApplication.shared.open(url)
        return true
      }
    case "manageLimited":
      return await MainActor.run { () -> Bool in
        guard Self.access() == "limited",
              let presenter = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow })
                .first?.rootViewController else { return false }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter.topmost)
        return true
      }
    default: throw PhotoInsightError("unsupported_command")
    }
  }

  /// Every photo and video of the last [days] (screenshots left out: their
  /// text is never read), newest first, plus the ones edited since [token].
  private func pending(days: Int, token: String?) -> [String: Any] {
    // Taken before anything is read: an edit made while this runs is
    // reported again next time rather than skipped.
    let current = PHPhotoLibrary.shared().currentChangeToken
    let options = PHFetchOptions()
    let since = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
    options.predicate = NSPredicate(format: "creationDate >= %@ AND (mediaType == %d OR mediaType == %d)",
                                    since as NSDate, PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    options.includeHiddenAssets = false
    let assets = PHAsset.fetchAssets(with: options)
    var ids: [String] = []
    ids.reserveCapacity(assets.count)
    assets.enumerateObjects { asset, _, _ in
      if !asset.mediaSubtypes.contains(.photoScreenshot) { ids.append(asset.localIdentifier) }
    }
    var updated: [String] = []
    // Without a complete change history every photo is tagged again.
    var reset = false
    if let token {
      if let data = Data(base64Encoded: token),
         let previous = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: data),
         let changes = try? PHPhotoLibrary.shared().fetchPersistentChanges(since: previous) {
        var seen = Set<String>()
        for change in changes {
          guard let details = try? change.changeDetails(for: .asset) else { reset = true; break }
          for id in details.updatedLocalIdentifiers where seen.insert(id).inserted { updated.append(id) }
        }
      } else { reset = true }
    }
    let next = (try? NSKeyedArchiver.archivedData(withRootObject: current, requiringSecureCoding: true))?.base64EncodedString()
    return ["ids": ids, "updated": reset ? [] : updated, "reset": reset, "token": next as Any]
  }

  /// Tags [ids] one by one until done or the phone asks to stop. An asset
  /// that cannot be read still answers (without labels), so it is not tried
  /// again on every run.
  private func analyze(_ ids: [String], places usePlaces: Bool, owner: String, language: String) async -> [String: Any] {
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    var byId: [String: PHAsset] = [:]
    assets.enumerateObjects { asset, _, _ in byId[asset.localIdentifier] = asset }
    var items: [[String: Any]] = []
    var stopped: String?
    for id in ids {
      if let reason = Self.pauseReason() { stopped = reason; break }
      guard let asset = byId[id], let created = asset.creationDate else {
        items.append(["id": id, "missing": true]); continue
      }
      let tags = asset.mediaType == .video ? await videoTags(asset) : await photoTags(asset)
      var item: [String: Any] = [
        "id": id, "at": Int((created.timeIntervalSince1970 * 1000).rounded()),
        "labels": tags.labels, "faces": tags.faces, "pets": tags.pets,
      ]
      if usePlaces, placesLock.withLock({ placesAllowed[owner] != false }), let location = asset.location, let name = await place(location, language: language) {
        item["place"] = name
      }
      items.append(item)
    }
    return ["items": items, "stopped": stopped as Any]
  }

  // MARK: Vision

  struct Tags { var labels: [String] = []; var faces = 0; var pets = 0 }

  private static let labelConfidence: Float = 0.35
  private static let petConfidence: VNConfidence = 0.5

  private func photoTags(_ asset: PHAsset) async -> Tags {
    guard let image = await thumbnail(asset) else { return Tags() }
    return Self.tags(image)
  }

  /// Three frames, merged: the strongest labels and the largest counts.
  private func videoTags(_ asset: PHAsset) async -> Tags {
    guard let video = await avAsset(asset) else { return Tags() }
    let generator = AVAssetImageGenerator(asset: video)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 384, height: 384)
    let seconds = max(asset.duration, 0.1)
    var merged = Tags(), confidence: [String: Float] = [:]
    for fraction in [0.1, 0.5, 0.9] {
      let time = CMTime(seconds: seconds * fraction, preferredTimescale: 600)
      guard let frame = try? await generator.image(at: time).image else { continue }
      let tags = Self.tags(frame)
      for (rank, label) in tags.labels.enumerated() { confidence[label] = max(confidence[label] ?? 0, 1 - Float(rank) * 0.01) }
      merged.faces = max(merged.faces, tags.faces)
      merged.pets = max(merged.pets, tags.pets)
    }
    merged.labels = confidence.sorted { $0.value > $1.value }.prefix(8).map(\.key)
    return merged
  }

  static func tags(_ image: CGImage) -> Tags {
    let classify = VNClassifyImageRequest(), faces = VNDetectFaceRectanglesRequest(), animals = VNRecognizeAnimalsRequest()
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do { try handler.perform([classify, faces, animals]) } catch { return Tags() }
    var tags = Tags()
    tags.labels = (classify.results ?? [])
      .filter { $0.confidence >= labelConfidence }
      .sorted { $0.confidence > $1.confidence }
      .prefix(8).map(\.identifier)
    tags.faces = faces.results?.count ?? 0
    tags.pets = (animals.results ?? []).filter { observation in
      observation.labels.contains { $0.confidence >= petConfidence }
    }.count
    return tags
  }

  /// A small local thumbnail; an asset kept only in iCloud is not downloaded.
  private func thumbnail(_ asset: PHAsset) async -> CGImage? {
    let options = PHImageRequestOptions()
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .fast
    options.isNetworkAccessAllowed = false
    options.isSynchronous = false
    return await withCheckedContinuation { continuation in
      PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 384, height: 384),
                                            contentMode: .aspectFit, options: options) { image, _ in
        continuation.resume(returning: image?.cgImage)
      }
    }
  }

  private func avAsset(_ asset: PHAsset) async -> AVAsset? {
    let options = PHVideoRequestOptions()
    options.isNetworkAccessAllowed = false
    options.deliveryMode = .fastFormat
    return await withCheckedContinuation { continuation in
      PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
        continuation.resume(returning: video)
      }
    }
  }

  // MARK: Places

  /// A district or landmark name; the coordinate is dropped right here.
  private func place(_ location: CLLocation, language: String) async -> String? {
    let key = String(format: "%.2f,%.2f", location.coordinate.latitude, location.coordinate.longitude)
    if let known = placesLock.withLock({ places[key] }) { return known.isEmpty ? nil : known }
    let locale = Locale(identifier: language == "zh" ? "zh_CN" : "en_US")
    // Apple gets the coordinate rounded to about a kilometre, never the
    // photo's own position.
    let rounded = CLLocation(latitude: (location.coordinate.latitude * 100).rounded() / 100,
                             longitude: (location.coordinate.longitude * 100).rounded() / 100)
    let marks = try? await geocoder.reverseGeocodeLocation(rounded, preferredLocale: locale)
    guard let mark = marks?.first else { return nil } // Not cached: a failure may be throttling.
    let name = (mark.areasOfInterest?.first ?? mark.subLocality ?? mark.locality ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    placesLock.withLock { places[key] = String(name.prefix(24)) }
    return name.isEmpty ? nil : String(name.prefix(24))
  }
}

struct PhotoInsightError: Error {
  let code: String
  init(_ code: String) { self.code = code }
}

private extension UIViewController {
  var topmost: UIViewController { presentedViewController?.topmost ?? self }
}
