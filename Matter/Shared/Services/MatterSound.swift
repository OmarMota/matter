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
import AVFoundation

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
    MatterSoundPlayer.shared.play(url, volume: min(1, level))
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

// MARK: - Player

/// Every Matter sound goes through one audio engine, in one format (48 kHz
/// stereo), instead of an NSSound each. With AirPods and spatial audio,
/// every new output stream makes macOS redo spatialisation for everything
/// playing: two sounds at once (a capture: shutter + card) made the music
/// skip, and Spotify sometimes stopped. The engine stays open a few seconds
/// after the last sound, so a burst of sounds is one stream.
private nonisolated final class MatterSoundPlayer: @unchecked Sendable {
  static let shared = MatterSoundPlayer()

  private static let voices = 4
  private static let idleStop: TimeInterval = 3

  private let queue = DispatchQueue(label: "com.omarmootamri.matter.sounds", qos: .userInitiated)
  private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
  private var engine: AVAudioEngine?
  private var players: [AVAudioPlayerNode] = []
  private var nextVoice = 0
  private var buffers: [String: AVAudioPCMBuffer] = [:]
  private var idleTimer: DispatchWorkItem?
  private var configObserver: NSObjectProtocol?

  func play(_ url: URL, volume: Float) {
    queue.async { [self] in
      guard let buffer = buffer(for: url), let engine = runningEngine() else { return }
      let player = players[nextVoice]
      nextVoice = (nextVoice + 1) % players.count
      player.stop()
      player.volume = volume
      player.scheduleBuffer(buffer, at: nil)
      player.play()
      scheduleStop(after: Double(buffer.frameLength) / format.sampleRate + Self.idleStop, engine: engine)
    }
  }

  /// The file in the shared format, read once (re-read when it changes,
  /// e.g. a new recording from Sound Studio).
  private func buffer(for url: URL) -> AVAudioPCMBuffer? {
    let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
    let key = "\(url.path)#\(stamp)"
    if let cached = buffers[key] { return cached }
    guard let file = try? AVAudioFile(forReading: url),
          let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: source)) != nil else { return nil }
    let converted: AVAudioPCMBuffer
    if source.format == format {
      converted = source
    } else {
      guard let converter = AVAudioConverter(from: source.format, to: format) else { return nil }
      if source.format.channelCount == 1 { converter.channelMap = [0, 0] } // mono in both ears
      let capacity = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / source.format.sampleRate) + 1024
      guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
      var fed = false
      var error: NSError?
      converter.convert(to: output, error: &error) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true
        status.pointee = .haveData
        return source
      }
      guard error == nil, output.frameLength > 0 else { return nil }
      converted = output
    }
    buffers = buffers.filter { !$0.key.hasPrefix("\(url.path)#") }
    buffers[key] = converted
    return converted
  }

  private func runningEngine() -> AVAudioEngine? {
    if let engine, engine.isRunning { return engine }
    let engine = self.engine ?? makeEngine()
    do {
      engine.prepare()
      try engine.start()
      return engine
    } catch {
      teardown()
      return nil
    }
  }

  private func makeEngine() -> AVAudioEngine {
    let engine = AVAudioEngine()
    players = (0..<Self.voices).map { _ in
      let player = AVAudioPlayerNode()
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: format)
      return player
    }
    nextVoice = 0
    // Output device changed (headphones in or out): rebuild on the next sound.
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in self?.queue.async { self?.teardown() } }
    self.engine = engine
    return engine
  }

  private func scheduleStop(after delay: TimeInterval, engine: AVAudioEngine) {
    idleTimer?.cancel()
    let stop = DispatchWorkItem { [weak self, weak engine] in
      // Thrown away, not just stopped: the next sound opens on whatever
      // output is current then.
      guard let self, let engine, self.engine === engine else { return }
      self.teardown()
    }
    idleTimer = stop
    queue.asyncAfter(deadline: .now() + delay, execute: stop)
  }

  private func teardown() {
    idleTimer?.cancel()
    idleTimer = nil
    if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    configObserver = nil
    engine?.stop()
    engine = nil
    players = []
  }
}
