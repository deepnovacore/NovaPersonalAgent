import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Things handed to NearSide from outside the app (the share sheet, a shortcut)
/// wait in the App Group container until the app takes them. Compiled into
/// the app and the share extension.
enum NovaInbox {
  static let itemLimit = 20, fileLimit = 4, textLimit = 20_000, fileBytes = 25 * 1024 * 1024
  private static let idPattern = try! NSRegularExpression(pattern: "^[A-F0-9-]{36}$")

  private static var group: String? {
    (Bundle.main.object(forInfoDictionaryKey: "NovaAppGroup") as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  static var root: URL? {
    guard let group, let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
    return base.appendingPathComponent("inbox", isDirectory: true)
  }

  /// What the user calls the assistant, set by the app, for copy shown outside it
  /// (the share sheet, notifications). "NearSide" until the app says otherwise.
  static var assistantName: String {
    get {
      let name = group.flatMap { UserDefaults(suiteName: $0) }?.string(forKey: "assistant_name")?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      // Saved before the rename, the old default name still reads as NearSide.
      return name.isEmpty || name.lowercased() == "nova" ? "NearSide" : name
    }
    set { group.flatMap { UserDefaults(suiteName: $0) }?.set(String(newValue.prefix(40)), forKey: "assistant_name") }
  }

  /// [text] with the assistant's name (NearSide) changed to [assistantName]. A CJK name
  /// drops the spaces that only set a Latin word apart from Chinese.
  static func named(_ text: String) -> String {
    let name = assistantName
    guard name != "NearSide" else { return text }
    var out = text
    if !name.unicodeScalars.allSatisfy({ $0.value < 0x2E80 }) {
      // A space between the name and Chinese on either side goes.
      let cjk = "[\\u2E80-\\uFFFF]"
      out = out.replacingOccurrences(of: "(?<=\(cjk)) NearSide(?![A-Za-z])", with: "NearSide", options: .regularExpression)
      out = out.replacingOccurrences(of: "NearSide(?![A-Za-z]) (?=\(cjk))", with: "NearSide", options: .regularExpression)
    }
    return out.replacingOccurrences(of: "NearSide(?![A-Za-z])", with: NSRegularExpression.escapedTemplate(for: name), options: .regularExpression)
  }

  /// The files an item keeps: at most [fileLimit], none empty or over [fileBytes].
  static func kept(_ files: [(name: String, data: Data)]) -> [(name: String, data: Data)] {
    files.prefix(fileLimit).filter { !$0.data.isEmpty && $0.data.count <= fileBytes }
  }

  /// Writes one item completely or not at all, and returns its id.
  @discardableResult
  static func add(note: String, text: String?, url: String?, files: [(name: String, data: Data)], root: URL? = NovaInbox.root) throws -> String {
    guard let root else { throw CocoaError(.fileNoSuchFile) }
    let note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
    let text = text.map { String($0.prefix(textLimit)) }
    let files = kept(files)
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
