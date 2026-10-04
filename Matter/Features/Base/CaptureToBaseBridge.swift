//
//  CaptureToBaseBridge.swift
//  Matter
//
//  Feeds finished captures into the Base so the capture flow builds the
//  library automatically (not just the ephemeral History). Opt-out via
//  `baseAutoImportCaptures` (default on). Requires capture history to be
//  enabled — that is where the completion signal comes from.
//

import Foundation

@MainActor
final class CaptureToBaseBridge {
  static let shared = CaptureToBaseBridge()

  private var observer: NSObjectProtocol?
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var isEnabled: Bool {
    get { defaults.object(forKey: PreferencesKeys.baseAutoImportCaptures) as? Bool ?? true }
    set { defaults.set(newValue, forKey: PreferencesKeys.baseAutoImportCaptures) }
  }

  func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .captureHistoryRecordAdded,
      object: nil,
      queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        self?.handle(note)
      }
    }
  }

  private func handle(_ note: Notification) {
    guard isEnabled,
          let record = note.userInfo?["record"] as? CaptureHistoryRecord,
          record.fileExists
    else { return }
    let url = record.fileURL
    let type = record.captureType
    Task {
      let result = await BaseLibraryStore.shared.importCapture(fileURL: url, captureType: type)
      if case .success(.inserted(let assetID)) = result {
        CaptureFileNamer.shared.track(assetID: assetID, fileURL: url)
      }
    }
  }
}
