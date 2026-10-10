//
//  VideoEditorProject.swift
//  Matter
//
//  A video project: a recording with its sounds kept apart, so they stay
//  editable. Recorders (Taccuino's scripts/record.mjs) write a `<slug>.matter/`
//  folder:
//
//    project.json   the manifest below
//    video.mp4      the picture only (silent)
//    sounds/*.wav   one file per sound effect, 48 kHz 16-bit
//    music.mp3      optional bed
//    cursor.json    optional: where the pointer is, 60 times a second
//
//  Matter imports it by copying the whole folder into its own storage
//  (`VideoEditorProjectStore`) and keeps the edit beside it in `matter.json`.
//

import Foundation

// MARK: - Bundle manifest (project.json)

/// `project.json` as recorders write it.
nonisolated struct VideoProjectManifest: Codable, Equatable {
  static let kind = "matter.video-project"
  static let supportedVersion = 1
  static let fileName = "project.json"
  static let bundleExtension = "matter"

  struct Sound: Codable, Equatable {
    var id: String
    var name: String?
    var kind: String?
    var file: String
    var start: TimeInterval
    var volume: Double?
  }

  struct Music: Codable, Equatable {
    var file: String
    var start: TimeInterval?
    var volume: Double?
    var fadeIn: TimeInterval?
    var fadeOut: TimeInterval?
    var name: String?
  }

  var kind: String?
  var version: Int?
  var title: String?
  var origin: String?
  /// ISO 8601, kept as written: together with the bundle path it identifies
  /// one recording across re-imports.
  var createdAt: String?
  var video: String
  var duration: TimeInterval?
  var sounds: [Sound]?
  var music: Music?
  /// The pointer's track (`cursor.json`), for zooms that follow it.
  var cursor: String?

  enum ManifestError: LocalizedError, Equatable {
    case notAProject
    case unsupportedVersion(Int)
    case unsafePath(String)
    case missingFile(String)

    var errorDescription: String? {
      switch self {
      case .notAProject:
        L10n.VideoProject.notAProject
      case .unsupportedVersion(let version):
        L10n.VideoProject.unsupportedVersion(version)
      case .unsafePath(let path):
        L10n.VideoProject.unsafePath(path)
      case .missingFile(let path):
        L10n.VideoProject.missingFile(path)
      }
    }
  }

  static func decode(_ data: Data) throws -> VideoProjectManifest {
    let manifest = try JSONDecoder().decode(VideoProjectManifest.self, from: data)
    if let kind = manifest.kind, kind != Self.kind {
      throw ManifestError.notAProject
    }
    if let version = manifest.version, version > Self.supportedVersion {
      throw ManifestError.unsupportedVersion(version)
    }
    return manifest
  }

  /// True for a folder holding a `project.json` (whatever its extension).
  static func isProjectBundle(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
          isDirectory.boolValue
    else { return false }
    return FileManager.default.fileExists(atPath: url.appendingPathComponent(fileName).path)
  }

  /// Every file the manifest names, relative to the bundle.
  var referencedFiles: [String] {
    [video] + (sounds ?? []).map(\.file) + [music?.file, cursor].compactMap { $0 }
  }

  /// Rejects absolute paths and anything that climbs out of the bundle, then
  /// checks every named file exists.
  func validateFiles(in bundleURL: URL) throws {
    let root = bundleURL.standardizedFileURL.path
    for path in referencedFiles {
      guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else {
        throw ManifestError.unsafePath(path)
      }
      let resolved = bundleURL.appendingPathComponent(path).standardizedFileURL.path
      guard resolved.hasPrefix(root + "/") else {
        throw ManifestError.unsafePath(path)
      }
      guard FileManager.default.fileExists(atPath: resolved) else {
        throw ManifestError.missingFile(path)
      }
    }
  }

  /// The sounds as editor clips. `durations` maps a file to its length in
  /// seconds (read from disk at import).
  func soundClips(durations: [String: TimeInterval]) -> [VideoEditorSoundClip] {
    var clips = (sounds ?? []).map { sound in
      VideoEditorSoundClip(
        id: sound.id,
        name: sound.name ?? (sound.kind ?? "Sound").capitalized,
        kind: (sound.kind ?? "sound").lowercased(),
        file: sound.file,
        start: sound.start,
        anchor: .source,
        duration: durations[sound.file] ?? 0,
        volume: sound.volume ?? 1
      )
    }
    if let music {
      clips.append(VideoEditorSoundClip(
        id: "music",
        name: music.name ?? "Music",
        kind: "music",
        file: music.file,
        start: music.start ?? 0,
        anchor: .output,
        duration: durations[music.file] ?? 0,
        volume: music.volume ?? 1,
        fadeIn: music.fadeIn ?? 0,
        fadeOut: music.fadeOut ?? 0
      ))
    }
    return clips
  }
}

// MARK: - Matter's record (matter.json)

/// What Matter keeps beside an imported project: where it came from, and the
/// edit recipe (the same JSON the editor's session store writes), saved as the
/// user edits.
nonisolated struct VideoProjectRecord: Codable, Equatable, Identifiable {
  static let currentSchemaVersion = 1
  static let fileName = "matter.json"

  var schemaVersion: Int
  var id: UUID
  var title: String
  var origin: String?
  /// `createdAt` from project.json, verbatim.
  var createdAt: String?
  var importedAt: Date
  var updatedAt: Date
  /// The `.matter` folder the project was imported from.
  var sourceBundlePath: String
  var videoFile: String
  var duration: TimeInterval
  /// The sounds as imported, the starting point and what Reset returns to.
  var importedSounds: [VideoEditorSoundClip]
  /// Nil until the first edit is saved.
  var editState: PersistedVideoEditorEditState?

  init(
    id: UUID = UUID(),
    manifest: VideoProjectManifest,
    sourceBundlePath: String,
    duration: TimeInterval,
    importedSounds: [VideoEditorSoundClip],
    importedAt: Date = Date()
  ) {
    schemaVersion = Self.currentSchemaVersion
    self.id = id
    let fallbackTitle = URL(fileURLWithPath: sourceBundlePath).deletingPathExtension().lastPathComponent
    title = manifest.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackTitle
    origin = manifest.origin
    createdAt = manifest.createdAt
    self.importedAt = importedAt
    updatedAt = importedAt
    self.sourceBundlePath = sourceBundlePath
    videoFile = manifest.video
    self.duration = duration
    self.importedSounds = importedSounds
    editState = nil
  }

  /// Sounds to open with: the saved edit's, or the imported ones.
  var currentSounds: [VideoEditorSoundClip] {
    editState?.soundClips ?? importedSounds
  }

  /// The recording date when the recorder wrote one, else the import date.
  var displayDate: Date {
    createdAt.flatMap { ISO8601DateFormatter().date(from: $0) } ?? importedAt
  }
}

/// An imported project on disk: its record and its directory.
nonisolated struct VideoEditorProject: Equatable, Identifiable {
  var record: VideoProjectRecord
  let directoryURL: URL

  var id: UUID { record.id }
  var videoURL: URL { directoryURL.appendingPathComponent(record.videoFile) }
  var thumbnailURL: URL { directoryURL.appendingPathComponent("matter-thumbnail.jpg") }
  /// Rendered (effected) sounds, keyed by their settings.
  var renderCacheURL: URL { directoryURL.appendingPathComponent("matter-cache", isDirectory: true) }

  func fileURL(for clip: VideoEditorSoundClip) -> URL {
    directoryURL.appendingPathComponent(clip.file)
  }

  /// The recorder's pointer track as the editor's mouse-tracking data, so a
  /// project gets the same cursor-following zooms as one of Matter's own
  /// recordings. Nil when the project has none.
  func cursorMetadata() -> RecordingMetadata? {
    struct Track: Decodable {
      var samplesPerSecond: Int?
      var width: Double?
      var height: Double?
      /// `[seconds, x, y]`, x and y as fractions of the picture from its top-left corner.
      var samples: [[Double]]
    }
    guard let data = try? Data(contentsOf: directoryURL.appendingPathComponent("cursor.json")),
          let track = try? JSONDecoder().decode(Track.self, from: data)
    else { return nil }
    let samples = track.samples.compactMap { sample -> RecordedMouseSample? in
      guard sample.count >= 3 else { return nil }
      return RecordedMouseSample(
        time: sample[0],
        normalizedX: CGFloat(sample[1]),
        normalizedY: CGFloat(sample[2]),
        isInsideCapture: true
      )
    }
    guard samples.count >= 2 else { return nil }
    return RecordingMetadata(
      coordinateSpace: .topLeftNormalized,
      captureSize: CGSize(width: track.width ?? 1920, height: track.height ?? 1080),
      samplesPerSecond: track.samplesPerSecond ?? 60,
      mouseSamples: samples
    )
  }
}

private extension String {
  nonisolated var nilIfEmpty: String? {
    isEmpty ? nil : self
  }
}
