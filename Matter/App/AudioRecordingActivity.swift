//
//  AudioRecordingActivity.swift
//  Matter
//
//  Audio recordings that run outside the screen recorder (meeting notes,
//  Camera Studio takes) report here, so the menu bar shows the same red REC
//  badge and elapsed time while Matter is listening.
//

import Combine
import Foundation

@MainActor
final class AudioRecordingActivity: ObservableObject {
  static let shared = AudioRecordingActivity()

  struct Recording {
    let startedAt: Date
    /// What the menu panel calls it ("Recording notes"); nil for "Recording".
    var title: String?
    /// False keeps the menu bar item as it is at rest: meeting notes must
    /// not show in a shared screen. The menu itself still lists the recording.
    var showsInMenuBar = true
    let stop: () -> Void
  }

  /// The audio recording in progress, nil when none.
  @Published private(set) var current: Recording?

  /// The recording's microphone level in dBFS, nil when it has none (yet).
  /// Not published: the menu panel polls it while open.
  private(set) var microphoneDecibels: Float?

  private init() {}

  func begin(at startedAt: Date = Date(), title: String? = nil, showsInMenuBar: Bool = true, stop: @escaping () -> Void) {
    current = Recording(startedAt: startedAt, title: title, showsInMenuBar: showsInMenuBar, stop: stop)
    microphoneDecibels = nil
  }

  func end() {
    current = nil
    microphoneDecibels = nil
  }

  /// The recorder reports what its microphone hears, about 20 times a second.
  func reportMicrophone(decibels: Float) {
    guard current != nil else { return }
    microphoneDecibels = decibels
  }

  /// "mm:ss" since the recording began, like the screen recorder's.
  var formattedDuration: String {
    guard let current else { return "00:00" }
    let seconds = max(0, Int(Date().timeIntervalSince(current.startedAt)))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
}
