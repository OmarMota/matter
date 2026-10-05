//
//  MatterSound.swift
//  Matter
//
//  Matter's own sounds, one per event. Each plays the user's recording from
//  Sound Studio when there is one (Application Support/Matter/Sounds/
//  <event>.wav), otherwise the built-in sound rendered by
//  tools/sounds/make_matter_sounds.py. All of them obey "Play sounds".
//

import AppKit

nonisolated enum MatterSound: String, CaseIterable, Identifiable, Sendable {
  case capture
  case recordStart = "record-start"
  case recordStop = "record-stop"
  case copy
  case dictationStart = "dictation-start"
  case dictationDone = "dictation-done"
  case error

  var id: String { rawValue }

  var title: String {
    switch self {
    case .capture: "Capture"
    case .recordStart: "Recording starts"
    case .recordStop: "Recording saved"
    case .copy: "Copied"
    case .dictationStart: "Dictation starts"
    case .dictationDone: "Dictation done"
    case .error: "Something failed"
    }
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

  private static let cache = NSCache<NSString, NSSound>()

  /// Plays the event's sound (custom first), unless sounds are off.
  func play(volume: Float = 1) {
    guard Self.soundsEnabled else { return }
    preview(volume: volume)
  }

  /// Plays it regardless of the "Play sounds" setting (for previews).
  func preview(volume: Float = 1) {
    guard let url = hasCustom ? customURL : bundledURL else { return }
    let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
    let key = "\(url.path)#\(stamp)" as NSString
    let template = Self.cache.object(forKey: key) ?? {
      let sound = NSSound(contentsOf: url, byReference: false)
      if let sound { Self.cache.setObject(sound, forKey: key) }
      return sound
    }()
    guard let sound = template?.copy() as? NSSound else { return }
    sound.volume = volume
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
  }
}
