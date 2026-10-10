//
//  DictationTextModel.swift
//  Matter
//
//  The text-only model that polishes dictation: Qwen3-4B-Instruct-2507, MLX
//  4-bit (~2.1 GB). Twice as fast as the vision model on the same text and
//  better at keeping the reply in the speaker's language. Downloaded once
//  from Hugging Face on request; the vision model remains the fallback.
//

import Foundation

@MainActor
final class DictationTextModel {
  static let shared = DictationTextModel()
  static let repo = "mlx-community/Qwen3-4B-Instruct-2507-4bit"

  enum State: Equatable {
    case notInstalled
    case downloading(Double)
    case installed
    case failed(String)
  }

  private(set) var state: State = .notInstalled

  nonisolated static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Models/Qwen3-4B-Instruct-2507-4bit", isDirectory: true)
  }

  nonisolated static var isInstalled: Bool {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: directory.path) else { return false }
    return entries.contains("config.json") && entries.contains("tokenizer.json")
      && entries.contains { $0.hasSuffix(".safetensors") }
  }

  private init() {
    state = Self.isInstalled ? .installed : .notInstalled
  }

  /// The folder changed under us (removed from setup).
  func refresh() {
    if case .downloading = state { return }
    state = Self.isInstalled ? .installed : .notInstalled
  }

  func install() {
    switch state {
    case .downloading, .installed: return
    default: break
    }
    state = .downloading(0)
    Task {
      do {
        try await download()
        state = Self.isInstalled ? .installed : .failed("Download incomplete")
      } catch {
        state = .failed(error.localizedDescription)
      }
    }
  }

  private func download() async throws {
    try await HuggingFaceModelDownloader.download(repo: Self.repo, to: Self.directory) { [weak self] fraction in
      if case .downloading = self?.state { self?.state = .downloading(fraction) }
    }
  }
}
