//
//  CameraStudioProject.swift
//  Matter
//
//  A Camera Studio project is a Video Producer project folder
//  (Video_Producer/projects/<id>). The copy and the takes live in
//  sections.json, which both Matter and Video Producer read and write, so the
//  script can be edited from either side. Takes are .mov files in footage/.
//

import AppKit
import Foundation

nonisolated enum CameraStudioFormat: String, Codable, CaseIterable, Identifiable, Sendable {
  case portrait = "9:16"
  case landscape = "16:9"
  case square = "1:1"
  case feed = "4:5"

  var id: String { rawValue }

  /// The video size in pixels; 1080 on the short side, like Instagram expects.
  var size: CGSize {
    switch self {
    case .portrait: CGSize(width: 1080, height: 1920)
    case .landscape: CGSize(width: 1920, height: 1080)
    case .square: CGSize(width: 1080, height: 1080)
    case .feed: CGSize(width: 1080, height: 1350)
    }
  }

  var aspect: CGFloat { size.width / size.height }
}

nonisolated struct CameraStudioTake: Codable, Identifiable, Hashable, Sendable {
  var id: String
  /// Path relative to the project folder, e.g. footage/s1-t2.mov.
  var file: String
  var duration: Double
  var createdAt: Date
  /// Where the edit starts and ends inside the take, in seconds. Set in
  /// Video Producer's Montaggio; kept here so saving from Matter doesn't drop them.
  var trimIn: Double?
  var trimOut: Double?
}

nonisolated struct CameraStudioSection: Codable, Identifiable, Hashable, Sendable {
  var id: String
  var title: String
  var text: String
  var takes: [CameraStudioTake] = []
  /// The take used in the edit; nil means the latest.
  var take: String?

  var selectedTake: CameraStudioTake? {
    take.flatMap { id in takes.first { $0.id == id } } ?? takes.last
  }

  var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
}

nonisolated struct CameraStudioDocument: Codable, Equatable, Sendable {
  var version = 1
  var title: String
  var format: CameraStudioFormat
  var sections: [CameraStudioSection]
  var updatedAt = Date()
  var updatedBy = "matter"

  static let fileName = "sections.json"

  static func decode(_ data: Data) throws -> CameraStudioDocument {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(CameraStudioDocument.self, from: data)
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  /// The next free id with the given prefix: s1, s2… or t1, t2…
  static func nextID(prefix: String, existing: [String]) -> String {
    let used = Set(existing)
    var n = existing.count + 1
    while used.contains("\(prefix)\(n)") { n += 1 }
    return "\(prefix)\(n)"
  }
}

/// The Video Producer folder (the one with studio/ and projects/), kept as a
/// security-scoped bookmark so the sandboxed app can write into it.
@MainActor
enum VideoProducerLocation {
  private static let bookmarkKey = "cameraStudio.videoProducerBookmark"
  private static var accessedURL: URL?

  static var url: URL? {
    if let accessedURL { return accessedURL }
    guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else {
      UserDefaults.standard.removeObject(forKey: bookmarkKey)
      return nil
    }
    _ = url.startAccessingSecurityScopedResource()
    if stale { save(url) }
    accessedURL = url
    return url
  }

  static var projectsURL: URL? { url?.appendingPathComponent("projects", isDirectory: true) }

  /// Asks for the folder; returns nil if cancelled or if it isn't Video Producer.
  @discardableResult
  static func choose() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.message = "Choose the Video_Producer folder (the one with studio/ and projects/)."
    panel.prompt = "Use This Folder"
    panel.directoryURL = url ?? FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/LowCoding/Omar/Workbench/Video_Producer")
    guard panel.runModal() == .OK, let picked = panel.url else { return nil }
    guard FileManager.default.fileExists(atPath: picked.appendingPathComponent("projects").path) else {
      let alert = NSAlert()
      alert.messageText = "This isn't a Video Producer folder"
      alert.informativeText = "Pick the folder that contains studio/ and projects/."
      alert.runModal()
      return nil
    }
    accessedURL?.stopAccessingSecurityScopedResource()
    accessedURL = nil
    save(picked)
    return url
  }

  /// Stops using the folder; the folder itself stays where it is.
  static func forget() {
    accessedURL?.stopAccessingSecurityScopedResource()
    accessedURL = nil
    UserDefaults.standard.removeObject(forKey: bookmarkKey)
  }

  private static func save(_ url: URL) {
    if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
      UserDefaults.standard.set(data, forKey: bookmarkKey)
    }
  }
}

/// Reads, writes and watches one project's sections.json.
@MainActor
final class CameraStudioProjectStore {
  let folder: URL
  private var lastModified: Date?
  private var timer: Timer?

  var id: String { folder.lastPathComponent }
  var documentURL: URL { folder.appendingPathComponent(CameraStudioDocument.fileName) }
  var footageURL: URL { folder.appendingPathComponent("footage", isDirectory: true) }

  init(folder: URL) {
    self.folder = folder
  }

  deinit { timer?.invalidate() }

  /// Projects in Video Producer, newest first; ones without sections.json are
  /// listed too and get one when opened.
  static func listProjects() -> [URL] {
    guard let root = VideoProducerLocation.projectsURL,
          let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
    else { return [] }
    return items
      .filter { !$0.lastPathComponent.hasPrefix("_") && FileManager.default.fileExists(atPath: $0.appendingPathComponent("project.json").path) }
      .sorted {
        let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return a > b
      }
  }

  /// Creates projects/<slug> with project.json, video.css and sections.json.
  static func create(title: String, format: CameraStudioFormat) throws -> CameraStudioProjectStore {
    guard let root = VideoProducerLocation.projectsURL else { throw CocoaError(.fileNoSuchFile) }
    var slug = slugify(title)
    var n = 2
    while FileManager.default.fileExists(atPath: root.appendingPathComponent(slug).path) {
      slug = "\(slugify(title))-\(n)"
      n += 1
    }
    let folder = root.appendingPathComponent(slug, isDirectory: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("footage"), withIntermediateDirectories: true)

    let project: [String: Any] = [
      "title": title,
      "width": Int(format.size.width),
      "height": Int(format.size.height),
      "fps": 30,
      "styles": ["video.css"],
      "scripts": ["video.js"],
      "footage": true,
    ]
    let projectData = try JSONSerialization.data(withJSONObject: project, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try projectData.write(to: folder.appendingPathComponent("project.json"), options: .atomic)
    let template = root.appendingPathComponent("_template/video.css")
    if FileManager.default.fileExists(atPath: template.path) {
      try? FileManager.default.copyItem(at: template, to: folder.appendingPathComponent("video.css"))
    }

    let store = CameraStudioProjectStore(folder: folder)
    let document = CameraStudioDocument(
      title: title,
      format: format,
      sections: [CameraStudioSection(id: "s1", title: "Opening", text: "")]
    )
    try store.save(document)
    return store
  }

  /// The document, or a fresh one built from project.json when the project
  /// was made in Video Producer and has no sections yet.
  func load() -> CameraStudioDocument {
    if let data = try? Data(contentsOf: documentURL), let document = try? CameraStudioDocument.decode(data) {
      lastModified = modificationDate()
      return document
    }
    var title = id
    var format = CameraStudioFormat.portrait
    if let data = try? Data(contentsOf: folder.appendingPathComponent("project.json")),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      title = json["title"] as? String ?? id
      if let w = json["width"] as? Double, let h = json["height"] as? Double {
        format = CameraStudioFormat.allCases.min { abs($0.aspect - w / h) < abs($1.aspect - w / h) } ?? .portrait
      }
    }
    return CameraStudioDocument(title: title, format: format, sections: [CameraStudioSection(id: "s1", title: "Opening", text: "")])
  }

  func save(_ document: CameraStudioDocument) throws {
    var document = document
    document.updatedAt = Date()
    document.updatedBy = "matter"
    try document.encoded().write(to: documentURL, options: .atomic)
    lastModified = modificationDate()
  }

  /// Calls `onChange` when another app (Video Producer, an editor) rewrites
  /// sections.json.
  func watch(onChange: @escaping @MainActor (CameraStudioDocument) -> Void) {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let date = self.modificationDate(), date != self.lastModified else { return }
        self.lastModified = date
        if let data = try? Data(contentsOf: self.documentURL), let document = try? CameraStudioDocument.decode(data) {
          onChange(document)
        }
      }
    }
  }

  func stopWatching() {
    timer?.invalidate()
    timer = nil
  }

  func newTakeURL(sectionID: String, takeID: String) -> URL {
    try? FileManager.default.createDirectory(at: footageURL, withIntermediateDirectories: true)
    return footageURL.appendingPathComponent("\(sectionID)-\(takeID).mov")
  }

  private func modificationDate() -> Date? {
    (try? documentURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
  }

  private static func slugify(_ title: String) -> String {
    let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
    let slug = folded.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
      .split(separator: "-").joined(separator: "-")
    return slug.isEmpty ? "video" : String(slug.prefix(40))
  }
}
