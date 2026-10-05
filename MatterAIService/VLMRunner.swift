//
//  VLMRunner.swift
//  MatterAIService
//
//  The actual MLX inference — Qwen3-VL-4B-Instruct-MLX-4bit. Only this target
//  links MLX. Loads the converted model on first use and keeps it resident
//  until `unload()`.
//

import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXRandom
import MLXVLM
import os.log

private let logger = Logger(subsystem: "com.omarmootamri.matter.MatterAIService", category: "VLMRunner")

enum VLMRunnerError: LocalizedError {
  case modelNotInstalled(URL)
  case modelLoadFailed(String)

  var errorDescription: String? {
    switch self {
    case let .modelNotInstalled(url): return "No model at \(url.path)."
    case let .modelLoadFailed(detail): return "Could not load the model: \(detail)."
    }
  }
}

actor VLMRunner {
  private var container: ModelContainer?
  private var loadedFrom: URL?

  private let parameters = GenerateParameters(temperature: 0.2, topP: 0.9)
  private let maxReplyCharacters = 4_000

  func generate(
    imageURL: URL,
    modelDirectory: URL,
    systemPrompt: String,
    userPrompt: String
  ) async throws -> String {
    let container = try await loadedContainer(modelDirectory: modelDirectory)
    MLXRandom.seed(UInt64(Date().timeIntervalSince1970 * 1000))

    let image: UserInput.Image =
      CIImage(contentsOf: imageURL).map(UserInput.Image.ciImage) ?? .url(imageURL)

    return try await container.perform { (context: ModelContext) -> String in
      var input = UserInput(chat: [
        .system(systemPrompt),
        .user(userPrompt, images: [image]),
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

  func generateText(
    modelDirectory: URL,
    systemPrompt: String,
    userPrompt: String
  ) async throws -> String {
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

  func warm(modelDirectory: URL) async throws {
    _ = try await loadedContainer(modelDirectory: modelDirectory)
  }

  func unload() {
    container = nil
    loadedFrom = nil
    MLX.GPU.clearCache()
  }

  private func loadedContainer(modelDirectory: URL) async throws -> ModelContainer {
    if let container, loadedFrom == modelDirectory { return container }

    guard FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path)
    else { throw VLMRunnerError.modelNotInstalled(modelDirectory) }

    MLX.GPU.set(cacheLimit: 32 * 1024 * 1024)
    do {
      let loaded = try await VLMModelFactory.shared.loadContainer(
        configuration: ModelConfiguration(directory: modelDirectory)
      )
      logger.info("Model loaded from \(modelDirectory.path, privacy: .public)")
      container = loaded
      loadedFrom = modelDirectory
      return loaded
    } catch {
      throw VLMRunnerError.modelLoadFailed(error.localizedDescription)
    }
  }
}
