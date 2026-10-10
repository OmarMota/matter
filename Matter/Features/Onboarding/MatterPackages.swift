//
//  MatterPackages.swift
//  Matter
//
//  The optional parts of Matter that take real space: the three on-device
//  models and the Video Producer folder. Nobody gets them by default — setup
//  says what each one does and how much it weighs, and the user ticks what
//  they use. On a Mac that already had Matter, the store finds what is on
//  disk, measures it, and setup asks which ones to keep.
//

import Combine
import Foundation

struct MatterPackage: Identifiable, Equatable, Sendable {
  enum ID: String, CaseIterable, Codable, Sendable {
    case speech, polish, vision, videoProducer
  }

  enum Source: Equatable, Sendable {
    /// Downloaded once from Hugging Face into `Models/<folder>`.
    case download(folder: String)
    /// A folder next to Matter that the user links; Matter never deletes it.
    case linkedFolder
  }

  let id: ID
  let symbol: String
  /// The tool, in the user's words.
  let name: String
  /// What it does.
  let does: String
  /// What actually lands on disk.
  let contents: String
  /// The size to expect before anything is on disk.
  let expectedBytes: Int64
  let source: Source
  /// A package that is useless without another one.
  let requires: ID?

  static let all: [MatterPackage] = [
    MatterPackage(
      id: .speech, symbol: "waveform", name: "Voice",
      does: "Hold Ctrl and talk in any app. Also transcribes your meetings.",
      contents: "Whisper large-v3 turbo", expectedBytes: 632_000_000,
      source: .download(folder: "WhisperKit"), requires: nil
    ),
    MatterPackage(
      id: .polish, symbol: "text.badge.checkmark", name: "Writing polish",
      does: "Cleans up each dictation in your style and writes meeting notes.",
      contents: "Qwen3 4B", expectedBytes: 2_100_000_000,
      source: .download(folder: "Qwen3-4B-Instruct-2507-4bit"), requires: .speech
    ),
    MatterPackage(
      id: .vision, symbol: "eye", name: "Image understanding",
      does: "Titles, tags and searchable text for everything you save in the Base.",
      contents: "Qwen3-VL 4B", expectedBytes: 2_900_000_000,
      source: .download(folder: "Qwen3-VL-4B-Instruct-MLX-4bit"), requires: nil
    ),
    MatterPackage(
      id: .videoProducer, symbol: "film", name: "Video Producer",
      does: "The studio for animated videos, the sound library and Camera Studio projects.",
      contents: "A folder next to Matter, with Node and Playwright", expectedBytes: 750_000_000,
      source: .linkedFolder, requires: nil
    ),
  ]

  static func named(_ id: ID) -> MatterPackage { all.first { $0.id == id }! }

  static func size(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowedUnits = bytes >= 1_000_000_000 ? .useGB : .useMB
    return formatter.string(fromByteCount: bytes)
  }
}

struct MatterPackageStatus: Equatable {
  var installed = false
  /// Measured on disk; nil until the first measure.
  var bytes: Int64?
  var progress: Double?
  /// "Preparing for this Mac…", or why a download failed.
  var message: String?
}

@MainActor
final class MatterPackageStore: ObservableObject {
  static let shared = MatterPackageStore()
  /// The packages the user ticked. Absent: never asked.
  static let chosenKey = "packages.chosen"

  /// What the store needs from the running app; replaced in tests.
  struct Live {
    var state: (MatterPackage.ID) -> (progress: Double?, message: String?) = { _ in (nil, nil) }
    var install: (MatterPackage.ID) -> Void = { _ in }
    var removed: (MatterPackage.ID) -> Void = { _ in }
    var videoProducerFolder: () -> URL? = { nil }
    var linkVideoProducer: () -> Void = {}
    var unlinkVideoProducer: () -> Void = {}
  }

  @Published private(set) var status: [MatterPackage.ID: MatterPackageStatus] = [:]
  /// The ticks on the setup page; saved by `apply()`.
  @Published private(set) var wanted: Set<MatterPackage.ID> = []
  @Published private(set) var freeBytes: Int64?

  let modelsRoot: URL
  private let defaults: UserDefaults
  private let live: Live
  private var measuring = false

  init(modelsRoot: URL = MatterPackageStore.defaultModelsRoot, defaults: UserDefaults = .standard, live: Live? = nil) {
    self.modelsRoot = modelsRoot
    self.defaults = defaults
    self.live = live ?? .app
    refresh()
    resetWanted()
  }

  nonisolated static var defaultModelsRoot: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Models", isDirectory: true)
  }

  // MARK: What is there

  var hasChosen: Bool { defaults.object(forKey: Self.chosenKey) != nil }

  var chosen: Set<MatterPackage.ID> {
    Set((defaults.stringArray(forKey: Self.chosenKey) ?? []).compactMap(MatterPackage.ID.init(rawValue:)))
  }

  var installed: [MatterPackage.ID] {
    MatterPackage.ID.allCases.filter { status[$0]?.installed == true }
  }

  /// Where a package's files are, when it has any.
  func location(of id: MatterPackage.ID) -> URL? {
    switch MatterPackage.named(id).source {
    case .download(let folder): return modelsRoot.appendingPathComponent(folder, isDirectory: true)
    case .linkedFolder: return live.videoProducerFolder()
    }
  }

  nonisolated static func isInstalled(_ id: MatterPackage.ID, modelsRoot: URL, videoProducer: URL?) -> Bool {
    let fm = FileManager.default
    switch MatterPackage.named(id).source {
    case .linkedFolder:
      guard let videoProducer else { return false }
      return fm.fileExists(atPath: videoProducer.appendingPathComponent("studio/server.mjs").path)
    case .download(let folder):
      let root = modelsRoot.appendingPathComponent(folder, isDirectory: true)
      if id == .speech {
        let encoder = "models/argmaxinc/whisperkit-coreml/\(DictationTranscriber.variant)/AudioEncoder.mlmodelc"
        return fm.fileExists(atPath: root.appendingPathComponent(encoder).path)
      }
      // A converted MLX model carries a config.json plus *.safetensors.
      guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { return false }
      return entries.contains("config.json") && entries.contains { $0.hasSuffix(".safetensors") }
    }
  }

  /// Presence and download progress: cheap, called on a timer while setup is open.
  func refresh() {
    let videoProducer = live.videoProducerFolder()
    var next = status
    for id in MatterPackage.ID.allCases {
      var entry = next[id] ?? MatterPackageStatus()
      let wasInstalled = entry.installed
      entry.installed = Self.isInstalled(id, modelsRoot: modelsRoot, videoProducer: videoProducer)
      (entry.progress, entry.message) = live.state(id)
      if entry.installed != wasInstalled { entry.bytes = nil }
      next[id] = entry
    }
    if next != status { status = next }
    if next.values.contains(where: { $0.installed && $0.bytes == nil }) { Task { await measure() } }
  }

  /// Real sizes of what is installed, and the space left on the disk.
  func measure() async {
    guard !measuring else { return }
    measuring = true
    defer { measuring = false }
    let targets = installed.compactMap { id in location(of: id).map { (id, $0) } }
    let root = modelsRoot
    let (sizes, free) = await Task.detached(priority: .utility) {
      (targets.map { ($0.0, Self.bytes(in: $0.1)) }, Self.freeSpace(near: root))
    }.value
    for (id, bytes) in sizes where status[id]?.installed == true { status[id]?.bytes = bytes }
    freeBytes = free
  }

  nonisolated static func bytes(in folder: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
      total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }
    return total
  }

  nonisolated private static func freeSpace(near url: URL) -> Int64? {
    var folder = url
    while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
    return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
      .volumeAvailableCapacityForImportantUsage
  }

  /// Installed size when known, the expected download otherwise.
  func bytes(of id: MatterPackage.ID) -> Int64 {
    status[id]?.bytes ?? MatterPackage.named(id).expectedBytes
  }

  // MARK: Choosing

  /// The ticks start from the saved choice; the first time, from what is
  /// already on disk (nothing, on a new Mac).
  func resetWanted() {
    wanted = hasChosen ? chosen.union(installed.filter { chosen.contains($0) }) : Set(installed)
  }

  func isWanted(_ id: MatterPackage.ID) -> Bool { wanted.contains(id) }

  func toggle(_ id: MatterPackage.ID) {
    if wanted.contains(id) {
      wanted.remove(id)
      // What needs it goes with it.
      for package in MatterPackage.all where package.requires == id { wanted.remove(package.id) }
    } else {
      wanted.insert(id)
      if let needed = MatterPackage.named(id).requires { wanted.insert(needed) }
    }
  }

  /// Ticked, not on disk, and Matter can fetch it.
  var toDownload: [MatterPackage.ID] {
    MatterPackage.all.filter {
      wanted.contains($0.id) && status[$0.id]?.installed != true && status[$0.id]?.progress == nil && $0.source != .linkedFolder
    }.map(\.id)
  }

  /// On disk, no longer ticked.
  var toRemove: [MatterPackage.ID] { installed.filter { !wanted.contains($0) } }

  var downloadBytes: Int64 { toDownload.reduce(0) { $0 + MatterPackage.named($1).expectedBytes } }

  /// Space that comes back: only what Matter deletes, not a linked folder.
  var freedBytes: Int64 {
    toRemove.filter { MatterPackage.named($0).source != .linkedFolder }.reduce(0) { $0 + bytes(of: $1) }
  }

  /// Saves the choice, deletes what was unticked, starts what is missing.
  /// Only package folders are touched — never dictations, meetings, projects
  /// or the library.
  func apply() {
    for id in toRemove { remove(id) }
    defaults.set(MatterPackage.ID.allCases.filter(wanted.contains).map(\.rawValue), forKey: Self.chosenKey)
    for id in toDownload { live.install(id) }
    refresh()
    Task { await measure() }
  }

  private func remove(_ id: MatterPackage.ID) {
    switch MatterPackage.named(id).source {
    case .download(let folder):
      let fm = FileManager.default
      try? fm.removeItem(at: modelsRoot.appendingPathComponent(folder, isDirectory: true))
      try? fm.removeItem(at: modelsRoot.appendingPathComponent(".staging-\(folder)", isDirectory: true))
    case .linkedFolder:
      live.unlinkVideoProducer()
    }
    live.removed(id)
  }

  func linkVideoProducer() {
    live.linkVideoProducer()
    refresh()
    if status[.videoProducer]?.installed == true { wanted.insert(.videoProducer) }
  }
}

extension MatterPackageStore.Live {
  /// The app's own model managers.
  @MainActor static var app: MatterPackageStore.Live {
    MatterPackageStore.Live(
      state: { id in
        switch id {
        case .speech:
          switch DictationController.shared.modelState {
          case .downloading(let p): return (p, nil)
          case .loading: return (nil, "Preparing for this Mac…")
          case .failed(let message): return (nil, message)
          case .ready, .notInstalled: return (nil, nil)
          }
        case .polish:
          switch DictationTextModel.shared.state {
          case .downloading(let p): return (p, nil)
          case .failed(let message): return (nil, message)
          case .installed, .notInstalled: return (nil, nil)
          }
        case .vision:
          return (AIModelManager.shared.downloadProgress, AIModelManager.shared.downloadError)
        case .videoProducer:
          return (nil, nil)
        }
      },
      install: { id in
        switch id {
        case .speech: DictationController.shared.prepare()
        case .polish: DictationTextModel.shared.install()
        case .vision:
          if !AIModelManager.shared.isEnabled { AIModelManager.shared.isEnabled = true }
          AIModelManager.shared.install()
        case .videoProducer: break
        }
      },
      removed: { id in
        switch id {
        case .speech: DictationController.shared.modelWasRemoved()
        case .polish: DictationTextModel.shared.refresh()
        case .vision: AIModelManager.shared.refresh()
        case .videoProducer: break
        }
      },
      videoProducerFolder: { VideoProducerLocation.url },
      linkVideoProducer: { VideoProducerLocation.choose() },
      unlinkVideoProducer: { VideoProducerLocation.forget() }
    )
  }
}
