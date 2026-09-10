//
//  MLXVLMEngine.swift
//  Matter
//
//  The real local backend: Qwen3-VL-4B-Instruct-MLX-4bit via MLX Swift.
//
//  Inert until the MLX packages are on the target (`MLXVLM` importable) AND a
//  converted model sits at `AIModelManager.modelDirectory`. The app keeps
//  compiling and running (OCR-only annotation) without either.
//
//  Later this same call is marshalled over XPC to
//  `CreativeAIAnnotationService.xpc` (§19) — see docs/MATTER_AI_WORKER.md.
//

#if canImport(MLXVLM)

import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXRandom
import MLXVLM
import os.log

private let logger = Logger(subsystem: "Matter", category: "MLXVLMEngine")

/// Loads the converted model on first use and keeps it resident until `unload()`
/// (§19: "Do not run the model continuously if it isn't needed").
actor MLXVLMEngine: VLMEngine {
  private let modelDirectory: URL
  private var container: ModelContainer?

  /// Sampling is deliberately near-greedy: the reply must be parseable JSON.
  private let parameters = GenerateParameters(temperature: 0.2, topP: 0.9)
  private let maxReplyCharacters = 4_000

  init(modelDirectory: URL) {
    self.modelDirectory = modelDirectory
  }

  nonisolated var isAvailable: Bool {
    get async {
      FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path)
    }
  }

  func generate(_ prompt: VLMPrompt) async throws -> String {
    let container = try await loadedContainer()
    MLXRandom.seed(UInt64(Date().timeIntervalSince1970 * 1000))

    let image: UserInput.Image =
      CIImage(contentsOf: prompt.imageURL).map(UserInput.Image.ciImage) ?? .url(prompt.imageURL)

    return try await container.perform { (context: ModelContext) -> String in
      var input = UserInput(chat: [
        .system(prompt.system),
        .user(prompt.user, images: [image]),
      ])
      input.processing.resize = .init(width: 768, height: 768)

      let lmInput = try await context.processor.prepare(input: input)
      let stream = try MLXLMCommon.generate(
        input: lmInput, parameters: self.parameters, context: context
      )

      var text = ""
      for await item in stream {
        if let chunk = item.chunk {
          text += chunk
          if text.count > self.maxReplyCharacters { break }
        }
      }
      return text
    }
  }

  func unload() {
    container = nil
    MLX.GPU.clearCache()
  }

  private func loadedContainer() async throws -> ModelContainer {
    if let container { return container }
    MLX.GPU.set(cacheLimit: 32 * 1024 * 1024)
    do {
      let loaded = try await VLMModelFactory.shared.loadContainer(
        configuration: ModelConfiguration(directory: modelDirectory)
      )
      logger.info("MLX VLM model loaded from \(self.modelDirectory.path, privacy: .public)")
      container = loaded
      return loaded
    } catch {
      throw VLMEngineError.modelLoadFailed(error.localizedDescription)
    }
  }
}

#endif
