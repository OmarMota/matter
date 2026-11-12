//
//  WallAPIModels.swift
//  Matter
//
//  Wire format for the Wall's local JSON API. Deliberately separate from the
//  DB-facing models (Asset/AssetDetail/AssetListItem) so the web UI's shape
//  can evolve without touching storage, and vice versa.
//

import AVFoundation
import ApplicationServices
import Foundation

struct ItemDTO: Encodable {
  let id: String
  let kind: String
  let title: String
  let isFavorite: Bool
  let isArchived: Bool
  let importedAt: Date
  let pixelWidth: Int?
  let pixelHeight: Int?
  let aspectRatio: Double
  let sourceDomain: String?
  let sourceURL: String?
  let isLinkPreview: Bool
  let byteSize: Int64
  /// File extension, upper-cased ("PNG", "MOV", "PDF") — shown on hover.
  let format: String
  let hasTags: Bool
  let hasThumbnail: Bool
  /// Changes whenever the row does; appended to media URLs so a replaced file
  /// or regenerated thumbnail isn't served from WebKit's cache.
  let version: Int64
  let searchText: String

  init(_ item: AssetListItem) {
    id = item.id
    kind = item.kind.rawValue
    title = item.effectiveTitle
    isFavorite = item.isFavorite
    isArchived = item.isArchived
    importedAt = item.importedAt
    pixelWidth = item.pixelWidth
    pixelHeight = item.pixelHeight
    aspectRatio = Double(item.aspectRatio)
    sourceDomain = item.sourceDomain
    sourceURL = item.sourceURLString
    isLinkPreview = item.isLinkPreview
    byteSize = item.byteSize
    format = (item.storedRelativePath as NSString).pathExtension.uppercased()
    hasTags = item.hasTags
    hasThumbnail = item.thumbnailRelativePath != nil
    version = Int64(item.updatedAt.timeIntervalSince1970 * 1000)
    searchText = item.searchText
  }
}

struct CollectionDTO: Encodable {
  let id: String
  let name: String
  let count: Int

  init(_ summary: CollectionSummary) {
    id = summary.id
    name = summary.name
    count = summary.count
  }
}

struct FactsDTO: Encodable {
  let kind: String
  let format: String
  let dimensions: String?
  let duration: String?
  let size: String
  let source: String
  let from: String?
  let importedAt: Date
}

struct DetailDTO: Encodable {
  let id: String
  let kind: String
  let title: String
  let customTitle: String?
  let summary: String?
  let notes: String?
  let tags: [String]
  let manualTags: [String]
  let isFavorite: Bool
  let isArchived: Bool
  let ocrText: String?
  let dominantColors: [String]
  let aiStatus: String?
  let collectionIDs: [String]
  let sourceDomain: String?
  let sourceURL: String?
  let isLinkPreview: Bool
  let version: Int64
  let facts: FactsDTO

  init(_ detail: AssetDetail, collectionIDs: [String]) {
    id = detail.asset.id
    kind = detail.asset.kind.rawValue
    title = detail.effectiveTitle
    customTitle = detail.user?.customTitle
    summary = detail.summary
    notes = detail.notes
    tags = detail.effectiveTags
    manualTags = detail.user?.manualTags ?? []
    isFavorite = detail.isFavorite
    isArchived = detail.isArchived
    ocrText = detail.ocrText
    dominantColors = detail.asset.dominantColors
    aiStatus = detail.ai?.status.rawValue
    self.collectionIDs = collectionIDs
    sourceDomain = detail.asset.sourceDomain
    sourceURL = detail.asset.sourceURLString
    isLinkPreview = detail.asset.isLinkPreview
    version = Int64(detail.asset.updatedAt.timeIntervalSince1970 * 1000)
    facts = FactsDTO(
      kind: detail.asset.kind.rawValue.capitalized,
      format: (detail.asset.storedRelativePath as NSString).pathExtension.uppercased(),
      dimensions: {
        guard let w = detail.asset.pixelWidth, let h = detail.asset.pixelHeight else { return nil }
        return "\(w) × \(h)"
      }(),
      duration: detail.asset.durationSeconds.map { String(format: "%.1fs", $0) },
      size: ByteCountFormatter.string(fromByteCount: detail.asset.byteSize, countStyle: .file),
      source: detail.asset.sourceKind.rawValue.capitalized,
      from: detail.asset.sourceDomain,
      importedAt: detail.asset.importedAt
    )
  }
}

/// What the web UI PATCHes back for a manual edit. All fields optional/omit-
/// able except the two arrays, which always describe the full desired state
/// (simpler than diffing add/remove on the wire).
struct MetadataEditDTO: Decodable {
  var customTitle: String?
  var notes: String?
  var manualTags: [String]?
  var removedAITags: [String]?
  var isFavorite: Bool?
  var isArchived: Bool?
}

struct ErrorDTO: Encodable {
  let error: String
}

struct OKDTO: Encodable {
  let ok = true
}

struct SavedDTO: Encodable {
  let saved: Bool
}

struct AIStatusDTO: Encodable {
  let state: String
  let detail: String?
}

/// Size of the folder captures are saved to (the export location), for the
/// Wall's toolbar. Walked off the main actor; hidden files are skipped.
struct StorageDTO: Encodable {
  let folderName: String
  let path: String
  let bytes: Int64
  let files: Int

  static func measure(_ folder: URL) async -> StorageDTO {
    await Task.detached(priority: .utility) {
      let (bytes, files) = walk(folder)
      return StorageDTO(folderName: folder.lastPathComponent, path: folder.path, bytes: bytes, files: files)
    }.value
  }

  nonisolated private static func walk(_ folder: URL) -> (bytes: Int64, files: Int) {
    var bytes: Int64 = 0
    var files = 0
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return (0, 0) }
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
      bytes += Int64(values.fileSize ?? 0)
      files += 1
    }
    return (bytes, files)
  }
}

// MARK: - Dictation

struct DictationStatusDTO: Encodable {
  struct Entry: Encodable {
    var id: String
    var date: String
    var text: String
    var raw: String
    var refined: Bool
    var edited: Bool
    var inserted: Bool
    var appName: String?
    var duration: Double
    var hasAudio: Bool
    var transcribeSeconds: Double?
    var polishSeconds: Double?
    var cancelled: Bool
    var meetingID: String?
    var meetingTitle: String?
  }

  struct Language: Encodable {
    var code: String
    var name: String
  }

  struct Day: Encodable {
    var day: String
    var words: Int
    var wordsPerMinute: Double
    var fillersPer100: Double
    var sentenceWords: Double
    var repeats: Int
    var variety: Double
  }

  struct Profile: Encodable {
    var name: String
    var summary: String
    var catchphrase: String
    var peak: String
    var peakNote: String
    var createdAt: String
    var coach: DictationCoach?
  }

  var enabled: Bool
  var widget: Bool
  var refine: Bool
  var languages: [String]
  var supportedLanguages: [Language]
  var modelState: String
  var modelProgress: Double?
  var modelError: String?
  var refinerAvailable: Bool
  var textModelState: String
  var textModelProgress: Double?
  var accessibility: Bool
  var microphone: String
  var entries: [Entry]
  var totalWords: Int
  var profile: Profile?
  /// Measured on the raw dictations and your meeting turns, live.
  var speaking: SpeakingMetrics
  /// The same numbers day by day, oldest first, with the pace.
  var speakingDays: [Day]
  var profileGenerating: Bool
  var profileError: String?
  var wordsUntilProfileUpdate: Int

  @MainActor
  init(_ controller: DictationController) {
    enabled = controller.isEnabled
    widget = controller.showsWidget
    refine = controller.refineEnabled
    languages = controller.languages
    // The defaults first, then the rest by name.
    let first = DictationTranscriber.defaultLanguages
    supportedLanguages = DictationTranscriber.supportedLanguages
      .map { Language(code: $0.key, name: $0.value) }
      .sorted { a, b in
        let (ia, ib) = (first.firstIndex(of: a.code) ?? first.count, first.firstIndex(of: b.code) ?? first.count)
        return ia != ib ? ia < ib : a.name < b.name
      }
    switch controller.modelState {
    case .notInstalled: modelState = "notInstalled"
    case .downloading(let p): modelState = "downloading"; modelProgress = p
    case .loading: modelState = "loading"
    case .ready: modelState = "ready"
    case .failed(let message): modelState = "failed"; modelError = message
    }
    refinerAvailable = DictationRefiner.isAvailable
    switch DictationTextModel.shared.state {
    case .notInstalled: textModelState = "notInstalled"
    case .downloading(let p): textModelState = "downloading"; textModelProgress = p
    case .installed: textModelState = "installed"
    case .failed(let message): textModelState = "failed: \(message)"
    }
    accessibility = AXIsProcessTrusted()
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: microphone = "granted"
    case .notDetermined: microphone = "notDetermined"
    default: microphone = "denied"
    }
    let iso = ISO8601DateFormatter()
    let fm = FileManager.default
    let meetings = NotetakerController.shared.store
    entries = controller.history.entries.map {
      Entry(id: $0.id, date: iso.string(from: $0.date), text: $0.text, raw: $0.raw, refined: $0.refined,
            edited: $0.edited, inserted: $0.inserted, appName: $0.appName, duration: $0.duration,
            hasAudio: fm.fileExists(atPath: DictationHistoryStore.audioURL(for: $0.id).path),
            transcribeSeconds: $0.transcribeSeconds, polishSeconds: $0.polishSeconds,
            cancelled: $0.cancelled ?? false, meetingID: $0.meetingID,
            meetingTitle: $0.meetingID.flatMap { meetings.meeting($0)?.title })
    }
    totalWords = controller.history.totalWords
    let voice = controller.voiceProfile
    profile = voice.profile.map {
      Profile(name: $0.name, summary: $0.summary, catchphrase: $0.catchphrase, peak: $0.peak,
              peakNote: $0.peakNote, createdAt: iso.string(from: $0.createdAt), coach: $0.coach)
    }
    speaking = SpeakingMetrics.measure(
      controller.history.entries.prefix(300).map(\.raw) + DictationVoiceProfileStore.meetingTurns()
    )
    speakingDays = controller.speakingDays.refresh(history: controller.history).suffix(90).map {
      Day(day: $0.day, words: $0.metrics.words, wordsPerMinute: $0.wordsPerMinute,
          fillersPer100: $0.metrics.fillersPer100, sentenceWords: $0.metrics.sentenceWords,
          repeats: $0.metrics.repeats, variety: $0.metrics.variety)
    }
    profileGenerating = voice.isGenerating
    profileError = voice.lastError
    wordsUntilProfileUpdate = voice.wordsUntilNextUpdate(totalWords: totalWords)
  }
}

// MARK: - Meetings

/// A meeting as stored, plus the dictations added to it from History.
struct MeetingDetailDTO: Encodable {
  struct Dictated: Encodable {
    var id: String
    var date: Date
    var text: String
  }

  var meeting: Meeting
  var dictated: [Dictated]

  init(meeting: Meeting, dictated: [DictationEntry]) {
    self.meeting = meeting
    self.dictated = dictated.map { Dictated(id: $0.id, date: $0.date, text: $0.text) }
  }

  private enum CodingKeys: String, CodingKey { case dictated }

  func encode(to encoder: Encoder) throws {
    try meeting.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(dictated, forKey: .dictated)
  }
}

struct MeetingsDTO: Encodable {
  struct Item: Encodable {
    var id: String
    var title: String
    var app: String?
    var startedAt: Date
    var duration: Double
    var status: String
    var error: String?
    var words: Int
    var overview: String?
    /// How far into the call the transcript has got, in seconds.
    var transcribedUntil: Double
  }

  var recording: Item?
  var suggest: Bool
  var speechReady: Bool
  var writerReady: Bool
  var meetings: [Item]

  @MainActor
  init(_ notetaker: NotetakerController) {
    func item(_ m: Meeting) -> Item {
      Item(id: m.id, title: m.title, app: m.app, startedAt: m.startedAt, duration: m.duration,
           status: m.status.rawValue, error: m.error, words: m.wordCount, overview: m.notes?.overview,
           transcribedUntil: m.transcribedUntil)
    }
    let all = notetaker.store.meetings
    recording = notetaker.activeMeetingID.flatMap { id in all.first { $0.id == id } }.map(item)
    suggest = notetaker.suggestsAutomatically
    speechReady = DictationController.shared.modelState == .ready
    writerReady = DictationRefiner.isAvailable
    meetings = all.filter { $0.id != notetaker.activeMeetingID }.map(item)
  }
}
