//
//  CrashLogCollector.swift
//  Matter
//
//  Keeps a record of every Matter crash. At launch it reads the reports macOS
//  wrote to ~/Library/Logs/DiagnosticReports since the last check (the app,
//  and the MatterAIService process), and saves a short summary — exception,
//  reason, the frames that matter — under Application Support/Matter/Crashes,
//  plus a line in the diagnostics log. Nothing is sent anywhere.
//

import Foundation

enum CrashLogCollector {
  struct Summary: Codable {
    var date: Date
    var process: String
    var file: String
    var exception: String
    var reason: String?
    var frames: [String]
  }

  private static let lastCheckKey = "diagnostics.crashes.lastCheck"

  static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Crashes", isDirectory: true)
  }

  static var count: Int {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.filter { $0.hasSuffix(".json") }.count ?? 0
  }

  static func collect() {
    let defaults = UserDefaults.standard
    let since = defaults.object(forKey: lastCheckKey) as? Date ?? .distantPast
    defaults.set(Date(), forKey: lastCheckKey)

    DispatchQueue.global(qos: .utility).async {
      let reports = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
      guard let files = try? FileManager.default.contentsOfDirectory(
        at: reports, includingPropertiesForKeys: [.contentModificationDateKey]
      ) else { return }

      for file in files where file.pathExtension == "ips"
        && (file.lastPathComponent.hasPrefix("Matter-") || file.lastPathComponent.hasPrefix("MatterAIService-")) {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        guard modified > since, let summary = summarize(file, date: modified) else { continue }
        save(summary)
        DiagnosticLogger.shared.log(.error, .lifecycle, "Previous crash recorded", context: [
          "process": summary.process, "exception": summary.exception,
          "reason": summary.reason ?? "", "top": summary.frames.first ?? "",
        ])
      }
    }
  }

  private static func summarize(_ file: URL, date: Date) -> Summary? {
    guard let text = try? String(contentsOf: file, encoding: .utf8),
          let newline = text.firstIndex(of: "\n"),
          let body = String(text[text.index(after: newline)...]).data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return nil }

    let exception = json["exception"] as? [String: Any]
    let type = [exception?["type"] as? String, exception?["signal"] as? String].compactMap { $0 }.joined(separator: " / ")

    // An Objective-C exception carries its own backtrace; prefer it.
    var frames: [String] = []
    if let asi = (json["asiBacktraces"] as? [String])?.first {
      frames = asi.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ") }
    } else if let threads = json["threads"] as? [[String: Any]], let images = json["usedImages"] as? [[String: Any]] {
      let index = json["faultingThread"] as? Int ?? 0
      let thread = threads.indices.contains(index) ? threads[index] : [:]
      for frame in (thread["frames"] as? [[String: Any]] ?? []) {
        let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? "?"
        frames.append("\(image) \(frame["symbol"] as? String ?? "?")")
      }
    }
    // Skip the generic throw/abort frames at the top.
    let noise = ["__exceptionPreprocess", "objc_exception_throw", "exceptionWithName", "_crashOnException", "abort", "__pthread_kill"]
    frames = Array(frames.filter { frame in !noise.contains { frame.contains($0) } }.prefix(14))

    return Summary(
      date: date,
      process: (json["procName"] as? String) ?? file.lastPathComponent.components(separatedBy: "-").first ?? "Matter",
      file: file.path,
      exception: type.isEmpty ? "unknown" : type,
      reason: (json["termination"] as? [String: Any])?["indicator"] as? String,
      frames: frames
    )
  }

  private static func save(_ summary: Summary) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let name = URL(fileURLWithPath: summary.file).deletingPathExtension().lastPathComponent
    try? encoder.encode(summary).write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
  }
}
