//
//  AnnotationService.swift
//  MatterAIService
//
//  Implements CreativeAIAnnotationProtocol. Owns a single VLMRunner (which
//  caches the loaded model across requests) and serialises calls onto it.
//

import Foundation

final class AnnotationService: NSObject, CreativeAIAnnotationProtocol {
  private let runner = VLMRunner()

  /// Drop the model this long after the last request, so an idle service does
  /// not hold 4B weights resident (§19).
  private var idleUnloadInterval: TimeInterval = 120
  private var idleUnloadTask: Task<Void, Never>?

  func annotateImage(
    atPath imagePath: String,
    modelDirectoryPath: String,
    systemPrompt: String,
    userPrompt: String,
    withReply reply: @escaping (String?, String?) -> Void
  ) {
    cancelIdleUnload()
    Task {
      defer { scheduleIdleUnload() }
      do {
        let text = try await runner.generate(
          imageURL: URL(fileURLWithPath: imagePath),
          modelDirectory: URL(fileURLWithPath: modelDirectoryPath, isDirectory: true),
          systemPrompt: systemPrompt,
          userPrompt: userPrompt
        )
        reply(text, nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }

  func generateText(
    modelDirectoryPath: String,
    systemPrompt: String,
    userPrompt: String,
    withReply reply: @escaping (String?, String?) -> Void
  ) {
    cancelIdleUnload()
    Task {
      defer { scheduleIdleUnload() }
      do {
        let text = try await runner.generateText(
          modelDirectory: URL(fileURLWithPath: modelDirectoryPath, isDirectory: true),
          systemPrompt: systemPrompt,
          userPrompt: userPrompt
        )
        reply(text, nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }

  func prewarm(
    modelDirectoryPath: String,
    keepAliveSeconds: Double,
    withReply reply: @escaping (String?) -> Void
  ) {
    cancelIdleUnload()
    idleUnloadInterval = max(120, min(keepAliveSeconds, 1800))
    Task {
      defer { scheduleIdleUnload() }
      do {
        try await runner.warm(modelDirectory: URL(fileURLWithPath: modelDirectoryPath, isDirectory: true))
        reply(nil)
      } catch {
        reply(error.localizedDescription)
      }
    }
  }

  func unloadModel(withReply reply: @escaping () -> Void) {
    cancelIdleUnload()
    Task {
      await runner.unload()
      reply()
    }
  }

  private func cancelIdleUnload() {
    idleUnloadTask?.cancel()
    idleUnloadTask = nil
  }

  private func scheduleIdleUnload() {
    cancelIdleUnload()
    let seconds = idleUnloadInterval
    idleUnloadTask = Task { [runner] in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      guard !Task.isCancelled else { return }
      await runner.unload()
    }
  }
}
