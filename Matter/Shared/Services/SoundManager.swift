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

  /// Play a named system sound only if the user hasn't disabled sounds.
  /// - Parameter name: System sound name (e.g. "Glass", "Pop", "Funk")
  static func play(_ name: String) {
    guard soundsEnabled else { return }
    NSSound(named: name)?.play()
  }

  /// A recording was saved: Matter's record-stop sound.
  static func playRecordingSaved() {
    MatterSound.recordStop.play()
  }

  /// A recording started (or restarted): Matter's record-start sound.
  static func playRecordingStarted() {
    MatterSound.recordStart.play()
  }

  /// A capture was taken: Matter's capture sound.
  static func playScreenshotCapture() {
    MatterSound.capture.play()
  }
}
