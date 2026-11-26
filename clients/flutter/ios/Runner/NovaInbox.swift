import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Things handed to Nova from outside the app (the share sheet, a shortcut)
/// wait in the App Group container until the app takes them. Compiled into
/// the app and the share extension.
enum NovaInbox {
  static let itemLimit = 20, fileLimit = 4, textLimit = 20_000, fileBytes = 25 * 1024 * 1024
  private static let idPattern = try! NSRegularExpression(pattern: "^[A-F0-9-]{36}$")

  static var root: URL? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String, !group.isEmpty,
      let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    return base.appendingPathComponent("inbox", isDirectory: true)
  }

  /// Writes one item completely or not at all, and returns its id.
  @discardableResult
  static func add(note: String, text: String?, url: String?, files: [(name: String, data: Data)], root: URL? = NovaInbox.root) throws -> String {
    guard let root else { throw CocoaError(.fileNoSuchFile) }
    let note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
    let text = text.map { String($0.prefix(textLimit)) }
    let files = files.prefix(fileLimit).filter { !$0.data.isEmpty && $0.data.count <= fileBytes }
    guard !files.isEmpty || !(text ?? "").isEmpty || !(url ?? "").isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let manager = FileManager.default
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    guard ids(root).count < itemLimit else { throw CocoaError(.fileWriteOutOfSpace) }
    let id = UUID().uuidString
    let staging = root.appendingPathComponent(".staging-\(id)", isDirectory: true)
    try manager.createDirectory(at: staging, withIntermediateDirectories: false)
    do {
      var names: [String] = []
      for (index, file) in files.enumerated() {
        let name = "\(index + 1)-\(safeName(file.name))"
        try file.data.write(to: staging.appendingPathComponent(name), options: .atomic)
        names.append(name)
      }
      var manifest: [String: Any] = ["id": id, "note": note, "files": names, "created_at": Int(Date().timeIntervalSince1970 * 1000)]
      if let text, !text.isEmpty { manifest["text"] = text }
      if let url, !url.isEmpty, url.count <= 4096 { manifest["url"] = url }
      try JSONSerialization.data(withJSONObject: manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
      try manager.moveItem(at: staging, to: root.appendingPathComponent(id, isDirectory: true))
    } catch {
      try? manager.removeItem(at: staging)
      throw error
    }
    return id
  }

  /// Waiting items, oldest first, with absolute file paths.
  static func list(root: URL? = NovaInbox.root) -> [[String: Any]] {
    guard let root else { return [] }
    var items: [[String: Any]] = []
    for id in ids(root) {
      let folder = root.appendingPathComponent(id, isDirectory: true)
      guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
        var manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let names = manifest["files"] as? [String] else { remove(id, root: root); continue }
      manifest["files"] = names.filter { !$0.contains("/") && $0 != "manifest.json" }.map {
        ["name": String($0.drop { $0 != "-" }.dropFirst()), "path": folder.appendingPathComponent($0).path]
      }
      items.append(manifest)
    }
    return items.sorted { ($0["created_at"] as? Int ?? 0) < ($1["created_at"] as? Int ?? 0) }
  }

  static func remove(_ id: String, root: URL? = NovaInbox.root) {
    guard let root, valid(id) else { return }
    try? FileManager.default.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
  }

  private static func valid(_ id: String) -> Bool {
    idPattern.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
  }
  private static func ids(_ root: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter(valid)
  }
  static func safeName(_ name: String) -> String {
    let cleaned = name.unicodeScalars.map { scalar -> Character in
      scalar.value < 0x20 || scalar.value == 0x7f || "/\\:".unicodeScalars.contains(scalar) ? "_" : Character(scalar)
    }
    let text = String(String(cleaned).suffix(120)).trimmingCharacters(in: .whitespaces)
    return text.isEmpty || text.hasPrefix(".") ? "file" + text : text
  }

  /// A picture redrawn as a JPEG no longer than [maxEdge] on its long side,
  /// small enough to send to a model. Decoded at the target size, so a large
  /// photo never sits in memory at full resolution.
  static func jpeg(_ data: Data, maxEdge: Int = 1280, quality: Double = 0.7) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxEdge,
      ] as CFDictionary) else { return nil }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
  }
}
