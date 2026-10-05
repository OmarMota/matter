//
//  XPCVLMEngine.swift
//  Matter
//
//  App-side VLMEngine that forwards generation to CreativeAIAnnotationService
//  over XPC (§19). The model and MLX live entirely in the service process, so
//  loading 4B weights never touches the app's memory lifecycle. A new
//  connection per request keeps things simple; the service caches the loaded
//  model across requests.
//

import Foundation
import os.log

private let logger = Logger(subsystem: "Matter", category: "XPCVLMEngine")

final class XPCVLMEngine: VLMEngine {
  private let modelDirectory: URL

  init(modelDirectory: URL) {
    self.modelDirectory = modelDirectory
  }

  var isAvailable: Bool {
    get async {
      FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path)
    }
  }

  func generate(_ prompt: VLMPrompt) async throws -> String {
    let connection = NSXPCConnection(serviceName: creativeAIAnnotationServiceName)
    connection.remoteObjectInterface = NSXPCInterface(with: CreativeAIAnnotationProtocol.self)
    connection.resume()
    defer { connection.invalidate() }

    let box = ContinuationBox()
    return try await withCheckedThrowingContinuation { continuation in
      box.continuation = continuation
      func finish(_ result: Result<String, Error>) { box.finish(result) }

      let proxy = connection.remoteObjectProxyWithErrorHandler { error in
        logger.error("XPC connection error: \(error.localizedDescription, privacy: .public)")
        finish(.failure(VLMEngineError.inferenceFailed(error.localizedDescription)))
      } as? CreativeAIAnnotationProtocol

      guard let proxy else {
        finish(.failure(VLMEngineError.inferenceFailed("could not obtain the AI service proxy")))
        return
      }

      proxy.annotateImage(
        atPath: prompt.imageURL.path,
        modelDirectoryPath: modelDirectory.path,
        systemPrompt: prompt.system,
        userPrompt: prompt.user
      ) { output, errorMessage in
        if let errorMessage {
          finish(.failure(VLMEngineError.inferenceFailed(errorMessage)))
        } else if let output, !output.isEmpty {
          finish(.success(output))
        } else {
          finish(.failure(VLMEngineError.inferenceFailed("the AI service returned no text")))
        }
      }
    }
  }
}

/// Guards against the XPC error handler and the reply block both resuming the
/// continuation (which would trap).
private final class ContinuationBox: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  var continuation: CheckedContinuation<String, Error>?

  func finish(_ result: Result<String, Error>) {
    lock.lock()
    let shouldResume = !done
    done = true
    let cont = continuation
    continuation = nil
    lock.unlock()
    if shouldResume { cont?.resume(with: result) }
  }
}

extension XPCVLMEngine {
  /// Text-only generation on the same local model (dictation clean-up).
  func generateText(system: String, user: String) async throws -> String {
    let connection = NSXPCConnection(serviceName: creativeAIAnnotationServiceName)
    connection.remoteObjectInterface = NSXPCInterface(with: CreativeAIAnnotationProtocol.self)
    connection.resume()
    defer { connection.invalidate() }

    let box = ContinuationBox()
    return try await withCheckedThrowingContinuation { continuation in
      box.continuation = continuation
      let proxy = connection.remoteObjectProxyWithErrorHandler { error in
        box.finish(.failure(VLMEngineError.inferenceFailed(error.localizedDescription)))
      } as? CreativeAIAnnotationProtocol
      guard let proxy else {
        box.finish(.failure(VLMEngineError.inferenceFailed("could not obtain the AI service proxy")))
        return
      }
      proxy.generateText(modelDirectoryPath: modelDirectory.path, systemPrompt: system, userPrompt: user) { output, errorMessage in
        if let errorMessage {
          box.finish(.failure(VLMEngineError.inferenceFailed(errorMessage)))
        } else if let output, !output.isEmpty {
          box.finish(.success(output))
        } else {
          box.finish(.failure(VLMEngineError.inferenceFailed("the AI service returned no text")))
        }
      }
    }
  }
}
