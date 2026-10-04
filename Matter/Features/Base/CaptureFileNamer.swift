//
//  CaptureFileNamer.swift
//  Matter
//
//  Gives captures findable file names. When a capture lands in the Base and
//  the on-device model titles it, the file in the capture folder is renamed
//  from "Matter_2026-10-04_21-48-47_819.png" to
//  "pricing-page-three-plans_2026-10-04_21-48.png" — the timestamp stays so
//  names remain unique and sortable. History follows the rename.
//
//  Only files still where the capture left them are touched, and never while
//  the capture's Quick Access card is on screen (an editor may be about to
//  save over it); those are retried for a few minutes, then left alone.
//

import Foundation

@MainActor
final class CaptureFileNamer {
  static let shared = CaptureFileNamer()

  private var pending: [String: URL] = [:]  // assetID -> capture file
  private var observer: NSObjectProtocol?
  private let defaults: UserDefaults
  private static let retryInterval: Duration = .seconds(15)
  private static let maxAttempts = 20

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var isEnabled: Bool {
    get { defaults.object(forKey: PreferencesKeys.baseAutoNameCaptures) as? Bool ?? true }
    set { defaults.set(newValue, forKey: PreferencesKeys.baseAutoNameCaptures) }
  }

  func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .baseAssetTitled, object: nil, queue: .main
    ) { [weak self] note in
      guard let id = note.userInfo?["assetID"] as? String, let title = note.userInfo?["title"] as? String else { return }
      MainActor.assumeIsolated { self?.titled(assetID: id, title: title) }
    }
  }

  func track(assetID: String, fileURL: URL) {
    guard isEnabled else { return }
    pending[assetID] = fileURL
  }

  private func titled(assetID: String, title: String) {
    guard let url = pending.removeValue(forKey: assetID), isEnabled else { return }
    Task { await rename(url, title: title, attempt: 0) }
  }

  private func rename(_ url: URL, title: String, attempt: Int) async {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    if QuickAccessManager.shared.items.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
      guard attempt < Self.maxAttempts else { return }
      try? await Task.sleep(for: Self.retryInterval)
      await rename(url, title: title, attempt: attempt + 1)
      return
    }
    guard let destination = Self.destination(for: url, title: title) else { return }
    do {
      try FileManager.default.moveItem(at: url, to: destination)
      _ = CaptureHistoryStore.shared.updateFilePath(from: url.path, to: destination.path)
      DiagnosticLogger.shared.log(.info, .history, "Capture renamed from AI title", context: [
        "from": url.lastPathComponent, "to": destination.lastPathComponent,
      ])
    } catch {
      DiagnosticLogger.shared.logError(.history, error, "Capture rename failed")
    }
  }

  // MARK: - Naming

  static func destination(for url: URL, title: String) -> URL? {
    let slug = slug(title)
    guard !slug.isEmpty else { return nil }
    let stamp = timestamp(in: url.deletingPathExtension().lastPathComponent)
      ?? Self.stampFormatter.string(from: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date())
    let directory = url.deletingLastPathComponent()
    let ext = url.pathExtension
    var candidate = directory.appendingPathComponent("\(slug)_\(stamp)").appendingPathExtension(ext)
    var index = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
      candidate = directory.appendingPathComponent("\(slug)_\(stamp)-\(index)").appendingPathExtension(ext)
      index += 1
    }
    return candidate
  }

  /// "Pricing page — three plans (dark)" → "pricing-page-three-plans-dark", ≤ 60 chars on a word boundary.
  static func slug(_ title: String) -> String {
    let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
      .lowercased()
    var words: [String] = []
    var current = ""
    for scalar in folded.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
        current.unicodeScalars.append(scalar)
      } else if !current.isEmpty {
        words.append(current)
        current = ""
      }
    }
    if !current.isEmpty { words.append(current) }
    var slug = ""
    for word in words {
      let next = slug.isEmpty ? word : "\(slug)-\(word)"
      if next.count > 60 { break }
      slug = next
    }
    return slug
  }

  /// Keeps the capture's own date and minute: "Matter_2026-10-04_21-48-47_819" → "2026-10-04_21-48".
  static func timestamp(in name: String) -> String? {
    guard let range = name.range(of: #"\d{4}-\d{2}-\d{2}_\d{2}-\d{2}"#, options: .regularExpression) else { return nil }
    return String(name[range])
  }

  private static let stampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd_HH-mm"
    return formatter
  }()
}

extension Notification.Name {
  /// Posted by BaseLibraryStore when the model gives an asset a title. userInfo: assetID, title.
  static let baseAssetTitled = Notification.Name("matter.baseAssetTitled")
}
