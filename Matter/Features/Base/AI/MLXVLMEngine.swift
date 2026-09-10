//
//  MLXVLMEngine.swift
//  Matter
//
//  The real local backend: Qwen3-VL-4B-Instruct-MLX-4bit via MLX Swift.
//
//  This whole file is inert until the MLX packages are added to the project
//  (`MLXVLM` becomes importable). It is not built otherwise, so the app keeps
//  compiling with OCR-only annotation. See docs/MATTER_AI_WORKER.md for the
//  package list, the model download, and the full `generate` body.
//

#if canImport(MLXVLM)

import Foundation
import MLXLMCommon
import MLXVLM

/// Loads the converted model on first use, keeps it resident while work is
/// pending, and lets it go when idle (§19: "Do not run the model continuously").
actor MLXVLMEngine: VLMEngine {
  private let modelDirectory: URL
  private var container: ModelContainer?

  init(modelDirectory: URL) {
    self.modelDirectory = modelDirectory
  }

  nonisolated var isAvailable: Bool {
    get async { FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path) }
  }

  func generate(_ prompt: VLMPrompt) async throws -> String {
    let container = try await loadedContainer()
    // TODO(ai-worker): build a UserInput with prompt.system / prompt.user and
    // the image at prompt.imageURL, run container.perform { … generate … },
    // collect the streamed text, return it. Kept as a stub so the seam is real
    // and typed without committing to an MLX API version we can't verify here.
    _ = container
    throw VLMEngineError.inferenceFailed("MLXVLMEngine.generate is not implemented yet")
  }

  private func loadedContainer() async throws -> ModelContainer {
    if let container { return container }
    do {
      let loaded = try await VLMModelFactory.shared.loadContainer(
        configuration: .init(directory: modelDirectory)
      )
      container = loaded
      return loaded
    } catch {
      throw VLMEngineError.modelLoadFailed(error.localizedDescription)
    }
  }

  func unload() {
    container = nil
  }
}

#endif
