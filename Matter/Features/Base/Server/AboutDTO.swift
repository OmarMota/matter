//
//  AboutDTO.swift
//  Matter
//
//  "About Matter": version, the Mac, and how much space every part of Matter
//  takes — the app, the Base library, captures, each AI model, dictation,
//  meetings, caches and logs. A listed folder nested in another (the Base
//  inside the captures folder, models inside app data) is counted only in its
//  own row.
//

import AppKit
import Foundation

struct AboutDTO: Encodable {
  struct Row: Encodable {
    var key: String
    var label: String
    var note: String?
    var path: String
    var bytes: Int64
    var files: Int
  }

  var version: String
  var build: String
  var system: String
  var rows: [Row]
  var total: Int64

  /// Folders the About page may reveal in Finder — nothing else.
  @MainActor
  static func revealablePaths() -> Set<String> {
    Set(sources().map(\.url.path))
  }

  @MainActor
  private static func sources() -> [(key: String, label: String, note: String?, url: URL)] {
    let fm = FileManager.default
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("Matter", isDirectory: true)
    let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
    var list: [(String, String, String?, URL)] = [("app", "App", "Matter.app", Bundle.main.bundleURL)]
    if let base = BaseLibraryStore.shared.location?.root {
      list.append(("base", "Base library", "Images, videos, links and documents you saved", base))
    }
    list.append(("captures", "Captures", "Screenshots and recordings", SandboxFileAccessManager.shared.resolvedExportDirectoryURL()))
    let models = support.appendingPathComponent("Models", isDirectory: true)
    let modelNames: [(String, String, String)] = [
      ("WhisperKit", "Speech model", "Whisper large-v3 turbo — dictation and meetings"),
      ("Qwen3-4B-Instruct-2507-4bit", "Writing model", "Qwen3 4B — polish and meeting notes"),
      (AIModelManager.modelDirectoryName, "Vision model", "Qwen3-VL 4B — understands the Base"),
    ]
    for (folder, label, note) in modelNames where fm.fileExists(atPath: models.appendingPathComponent(folder).path) {
      list.append(("model-\(folder)", label, note, models.appendingPathComponent(folder, isDirectory: true)))
    }
    list.append(("dictation", "Dictation", "History, recordings and voice profile", DictationHistoryStore.directory))
    list.append(("meetings", "Meetings", "Recordings, transcripts and notes", MeetingStore.root))
    list.append(("data", "App data", "Library database, history, sessions", support))
    list.append(("caches", "Caches", "Thumbnails and temporary files", library.appendingPathComponent("Caches/\(Bundle.main.bundleIdentifier ?? "com.omarmootamri.matter")", isDirectory: true)))
    list.append(("logs", "Logs", "Diagnostics and crash summaries", library.appendingPathComponent("Logs/Matter", isDirectory: true)))
    return list.map { (key: $0.0, label: $0.1, note: $0.2, url: $0.3) }
  }

  @MainActor
  static func measure() async -> AboutDTO {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "?"
    let build = info["CFBundleVersion"] as? String ?? "?"
    let system = Self.systemLine()
    let sources = sources()

    let rows: [Row] = await Task.detached(priority: .utility) {
      let paths = sources.map(\.url.standardizedFileURL.path)
      return sources.enumerated().map { index, source in
        // "App data" contains models, dictation and meetings: count only the rest.
        let others = paths.enumerated().filter { $0.offset != index && $0.element.hasPrefix(paths[index] + "/") }.map(\.element)
        let (bytes, files) = walk(source.url, skipping: Set(others))
        return Row(key: source.key, label: source.label, note: source.note, path: source.url.path, bytes: bytes, files: files)
      }
    }.value

    // Each folder skips the listed folders nested in it, so nothing is
    // counted twice and the rows add up.
    let total = rows.reduce(Int64(0)) { $0 + $1.bytes }
    return AboutDTO(version: version, build: build, system: system, rows: rows, total: total)
  }

  nonisolated private static func walk(_ folder: URL, skipping: Set<String>) -> (Int64, Int) {
    var bytes: Int64 = 0
    var files = 0
    let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return (0, 0) }
    for case let url as URL in enumerator {
      if skipping.contains(url.standardizedFileURL.path) {
        enumerator.skipDescendants()
        continue
      }
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
      bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
      files += 1
    }
    return (bytes, files)
  }

  @MainActor
  private static func systemLine() -> String {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var chip = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("machdep.cpu.brand_string", &chip, &size, nil, 0)
    var memory: UInt64 = 0
    var memSize = MemoryLayout<UInt64>.size
    sysctlbyname("hw.memsize", &memory, &memSize, nil, 0)
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return "\(String(cString: chip)) · \(memory / 1_073_741_824) GB · macOS \(os.majorVersion).\(os.minorVersion)"
  }
}
