//
//  SoundManager.swift
//  Matter
//
//  Centralized sound playback gated by the user's "Play Sounds" preference.
//  Matter's own event sounds live in MatterSound.
//

import AppKit

/// Gates all sound playback on the `playSounds` user preference.
enum SoundManager {
  private static var soundsEnabled: Bool {
    UserDefaults.standard.object(forKey: PreferencesKeys.playSounds) as? Bool ?? true
  }

  /// Play a named system sound only if the user hasn't disabled sounds, at
  /// the Settings › Sound volume.
  /// - Parameter name: System sound name (e.g. "Glass", "Pop", "Funk")
  static func play(_ name: String) {
    let level = MatterSound.volume
    guard soundsEnabled, level > 0, let sound = NSSound(named: name) else { return }
    sound.volume = level
    sound.play()
  }

  /// A recording was saved: Matter's record-stop sound.
  static func playRecordingSaved() {
    MatterSound.recordStop.play()
  }

  /// A recording started (or restarted): Matter's record-start sound.
  /// Returns how long it plays, so the recorder can keep it out of the mic.
  @discardableResult
  static func playRecordingStarted() -> TimeInterval {
    playTimed(.recordStart)
  }

  /// Plays a Matter sound and returns its length in seconds (0 when it is
  /// switched off), for recorders that must not pick their own cue up.
  @discardableResult
  static func playTimed(_ sound: MatterSound) -> TimeInterval {
    guard soundsEnabled, sound.isEnabled,
          let url = sound.hasCustom ? sound.customURL : sound.bundledURL else { return 0 }
    sound.play()
    return NSSound(contentsOf: url, byReference: true)?.duration ?? 0
  }

  /// A capture was taken: Matter's capture sound.
  static func playScreenshotCapture() {
    MatterSound.capture.play()
  }
}
