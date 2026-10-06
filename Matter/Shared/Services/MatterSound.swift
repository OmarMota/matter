//
//  MatterSound.swift
//  Matter
//
//  Matter's own sounds, one per event. Each plays the user's recording from
//  Sound Studio when there is one (Application Support/Matter/Sounds/
//  <event>.wav), otherwise the built-in sound rendered by
//  tools/sounds/make_matter_sounds.py. All of them obey "Play sounds" and
//  the volume in Settings › Sound.
//

import AppKit

nonisolated enum MatterSound: String, CaseIterable, Identifiable, Sendable {
  case capture
  case cardAppear = "card-appear"
  case cardDismiss = "card-dismiss"
  case copy
  case paste
  case save
  case delete
  case done
  case recordStart = "record-start"
  case recordPause = "record-pause"
  case recordResume = "record-resume"
  case recordStop = "record-stop"
  case dictationStart = "dictation-start"
  case dictationDone = "dictation-done"
  case dictationCancel = "dictation-cancel"
  case notesStart = "notes-start"
  case notesReady = "notes-ready"
  case compressDone = "compress-done"
  case error

  var id: String { rawValue }

  var title: String {
    switch self {
    case .capture: "Capture"
    case .cardAppear: "Capture card appears"
    case .cardDismiss: "Capture card closes"
    case .copy: "Copied"
    case .paste: "Pasted from history"
    case .save: "Saved"
    case .delete: "Deleted"
    case .done: "Done"
    case .recordStart: "Recording starts"
    case .recordPause: "Recording paused"
    case .recordResume: "Recording resumed"
    case .recordStop: "Recording saved"
    case .dictationStart: "Dictation starts"
    case .dictationDone: "Dictation done"
    case .dictationCancel: "Dictation cancelled"
    case .notesStart: "Meeting notes start"
    case .notesReady: "Meeting notes ready"
    case .compressDone: "Compression done"
    case .error: "Something failed"
    }
  }

  /// Groups for the list in Sound Studio.
  var group: String {
    switch self {
    case .capture, .cardAppear, .cardDismiss, .copy, .paste, .save, .delete, .done: "Captures"
    case .recordStart, .recordPause, .recordResume, .recordStop: "Recording"
    case .dictationStart, .dictationDone, .dictationCancel, .notesStart, .notesReady: "Voice"
    case .compressDone, .error: "Other"
    }
  }

  /// Each sound can be switched off on its own (on by default).
  var isEnabled: Bool {
    get { UserDefaults.standard.object(forKey: "matterSound.\(rawValue).enabled") as? Bool ?? true }
    nonmutating set { UserDefaults.standard.set(newValue, forKey: "matterSound.\(rawValue).enabled") }
  }

  /// The built-in sound shipped with the app.
  var bundledURL: URL? {
    Bundle.main.url(forResource: "Matter-\(rawValue)", withExtension: "wav", subdirectory: "Sounds")
      ?? Bundle.main.url(forResource: "Matter-\(rawValue)", withExtension: "wav")
  }

  /// Where a sound made in Sound Studio replaces the built-in one.
  var customURL: URL {
    Self.folder.appendingPathComponent("\(rawValue).wav")
  }

  var hasCustom: Bool { FileManager.default.fileExists(atPath: customURL.path) }

  static var folder: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/Sounds", isDirectory: true)
  }

  private static var soundsEnabled: Bool {
    UserDefaults.standard.object(forKey: PreferencesKeys.playSounds) as? Bool ?? true
  }

  /// Settings › Sound volume when the user never moved it: well under
  /// full, the sounds are there to confirm, not to announce.
  static let defaultVolume = 0.45

  /// The volume every Matter sound is scaled by (0 is silent).
  static var volume: Float {
    let stored = UserDefaults.standard.object(forKey: PreferencesKeys.soundVolume) as? Double ?? defaultVolume
    return Float(min(1, max(0, stored)))
  }

  private static let cache = NSCache<NSString, NSSound>()

  /// Plays the event's sound (custom first), unless sounds are off, or
  /// this one is.
  func play(volume: Float = 1) {
    guard Self.soundsEnabled, isEnabled else { return }
    preview(volume: volume)
  }

  /// Plays it regardless of the "Play sounds" setting (for previews), still
  /// scaled by the Settings volume.
  func preview(volume: Float = 1) {
    let level = volume * Self.volume
    guard level > 0, let url = hasCustom ? customURL : bundledURL else { return }
    let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
    let key = "\(url.path)#\(stamp)" as NSString
    let template = Self.cache.object(forKey: key) ?? {
      let sound = NSSound(contentsOf: url, byReference: false)
      if let sound { Self.cache.setObject(sound, forKey: key) }
      return sound
    }()
    guard let sound = template?.copy() as? NSSound else { return }
    sound.volume = min(1, level)
    sound.play()
  }

  /// Makes `file` this event's sound.
  func setCustom(from file: URL) throws {
    try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: customURL.path) { try FileManager.default.removeItem(at: customURL) }
    try FileManager.default.copyItem(at: file, to: customURL)
  }

  /// Back to the built-in sound.
  func resetCustom() {
    try? FileManager.default.removeItem(at: customURL)
    try? FileManager.default.removeItem(at: customURL.deletingPathExtension().appendingPathExtension("json"))
  }
}
