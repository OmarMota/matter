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

  func annotateImage(
    atPath imagePath: String,
    modelDirectoryPath: String,
    systemPrompt: String,
    userPrompt: String,
    withReply reply: @escaping (String?, String?) -> Void
  ) {
    Task {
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

  func unloadModel(withReply reply: @escaping () -> Void) {
    Task {
      await runner.unload()
      reply()
    }
  }
}
