//
//  EditorReplaceBridge.swift
//  Matter
//
//  Keeps the records that point at a file current after the video editor's
//  Replace rewrote it: the Base re-reads the asset (same id, new facts and
//  thumbnail), History follows a container change and drops its stale
//  thumbnail. Files neither one knows about are ignored.
//

import Foundation

@MainActor
final class EditorReplaceBridge {
  static let shared = EditorReplaceBridge()

  private var observer: NSObjectProtocol?

  func start() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: .videoEditorDidReplaceFile,
      object: nil,
      queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        self?.handle(note)
      }
    }
  }

  private func handle(_ note: Notification) {
    guard let originalURL = note.userInfo?["originalURL"] as? URL,
          let url = note.userInfo?["url"] as? URL,
          FileManager.default.fileExists(atPath: url.path)
    else { return }

    if url.path != originalURL.path {
      CaptureHistoryStore.shared.updateFilePath(from: originalURL.path, to: url.path)
    }
    CaptureHistoryStore.shared.markFileChanged(at: url)

    Task {
      await BaseLibraryStore.shared.refreshReplacedFile(originalURL: originalURL, newURL: url)
    }
  }
}
