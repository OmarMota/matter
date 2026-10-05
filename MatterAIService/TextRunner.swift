//
//  TextRunner.swift
//  MatterAIService
//
//  Text-only MLX inference for dictation clean-up (Qwen3-4B-Instruct-2507).
//  A plain language model generates about twice as fast as the vision model
//  on the same prompt, and follows the reply-language instruction better.
//

import Foundation
import MLX
import MLXLLM
import MLXLMCommon

actor TextRunner {
  private var container: ModelContainer?
  private var loadedFrom: URL?
  private let maxReplyCharacters = 12_000

  /// True when `directory` holds a text-only model (no image processor).
  nonisolated static func isTextModel(_ directory: URL) -> Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: directory.appendingPathComponent("config.json").path)
      && !fm.fileExists(atPath: directory.appendingPathComponent("preprocessor_config.json").path)
  }

  func warm(modelDirectory: URL) async throws {
    _ = try await loadedContainer(modelDirectory: modelDirectory)
  }

  func generate(modelDirectory: URL, systemPrompt: String, userPrompt: String) async throws -> String {
    let container = try await loadedContainer(modelDirectory: modelDirectory)
    return try await container.perform { (context: ModelContext) -> String in
      let input = UserInput(chat: [.system(systemPrompt), .user(userPrompt)])
      let lmInput = try await context.processor.prepare(input: input)
      let stream = try MLXLMCommon.generate(
        input: lmInput, parameters: GenerateParameters(temperature: 0.1, topP: 0.9), context: context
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
    loadedFrom = nil
  }

  private func loadedContainer(modelDirectory: URL) async throws -> ModelContainer {
    if let container, loadedFrom == modelDirectory { return container }
    let loaded = try await LLMModelFactory.shared.loadContainer(
      configuration: ModelConfiguration(directory: modelDirectory)
    )
    container = loaded
    loadedFrom = modelDirectory
    return loaded
  }
}
