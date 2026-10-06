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
    let stop: () -> Void
  }

  /// The audio recording in progress, nil when none.
  @Published private(set) var current: Recording?

  private init() {}

  func begin(at startedAt: Date = Date(), stop: @escaping () -> Void) {
    current = Recording(startedAt: startedAt, stop: stop)
  }

  func end() {
    current = nil
  }

  /// "mm:ss" since the recording began, like the screen recorder's.
  var formattedDuration: String {
    guard let current else { return "00:00" }
    let seconds = max(0, Int(Date().timeIntervalSince(current.startedAt)))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
}
