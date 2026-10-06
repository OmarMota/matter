//
//  QuickAccessSound.swift
//  Matter
//
//  Sound feedback for QuickAccess actions, played with Matter's own sounds
//

import AppKit

/// Sound effects for QuickAccess interactions
enum QuickAccessSound {
  case appear
  case dismiss
  case copy
  case save
  case delete
  case complete
  case failed

  /// Plays this event's Matter sound (replaceable and switchable in Sound Studio).
  /// - Parameter reduceMotion: When true, sounds are disabled for accessibility
  func play(reduceMotion: Bool = false) {
    guard shouldPlay(reduceMotion: reduceMotion) else { return }
    matterSound.play(volume: volume)
  }

  var matterSound: MatterSound {
    switch self {
    case .appear: .cardAppear
    case .dismiss: .cardDismiss
    case .copy: .copy
    case .save: .save
    case .delete: .delete
    case .complete: .done
    case .failed: .error
    }
  }

  func shouldPlay(
    reduceMotion: Bool,
    defaults: UserDefaults = .standard
  ) -> Bool {
    guard !reduceMotion else { return false }
    let soundsEnabled = defaults.object(forKey: PreferencesKeys.playSounds) as? Bool ?? true
    guard soundsEnabled else { return false }

    switch self {
    case .complete, .failed:
      return true
    case .appear, .dismiss, .copy, .save, .delete:
      return defaults.object(forKey: PreferencesKeys.quickAccessPlaySounds) as? Bool ?? true
    }
  }

  /// Volume level for this sound (0.0 - 1.0), before Settings › Sound scales it
  private var volume: Float {
    switch self {
    case .appear:
      return 0.3
    case .dismiss:
      return 0.4
    case .copy:
      return 0.5
    case .save:
      return 0.4
    case .delete:
      return 0.3
    case .complete:
      return 0.3
    case .failed:
      return 0.4
    }
  }
}
