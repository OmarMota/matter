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

  private struct RepoInfo: Decodable {
    struct Sibling: Decodable { let rfilename: String }
    let siblings: [Sibling]
  }

  private func download() async throws {
    let api = URL(string: "https://huggingface.co/api/models/\(Self.repo)")!
    let (data, _) = try await URLSession.shared.data(from: api)
    let files = try JSONDecoder().decode(RepoInfo.self, from: data).siblings.map(\.rfilename)
      .filter { !$0.contains("/") && $0 != "README.md" && !$0.hasPrefix(".") }

    // Download into a staging folder so a half-finished model is never used.
    let staging = Self.directory.deletingLastPathComponent()
      .appendingPathComponent(".staging-\(Self.directory.lastPathComponent)", isDirectory: true)
    try? FileManager.default.removeItem(at: staging)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

    // Weights dominate the size; count progress by file, weights weighted.
    let weights = files.map { $0.hasSuffix(".safetensors") ? 50.0 : 1.0 }
    let total = weights.reduce(0, +)
    var done = 0.0
    for (file, weight) in zip(files, weights) {
      let url = URL(string: "https://huggingface.co/\(Self.repo)/resolve/main/\(file)")!
      let (temp, response) = try await URLSession.shared.download(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
      try FileManager.default.moveItem(at: temp, to: staging.appendingPathComponent(file))
      done += weight
      state = .downloading(done / total)
    }
    try? FileManager.default.removeItem(at: Self.directory)
    try FileManager.default.moveItem(at: staging, to: Self.directory)
  }
}
