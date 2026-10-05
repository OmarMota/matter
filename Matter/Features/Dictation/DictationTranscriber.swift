//
//  DictationTranscriber.swift
//  Matter
//
//  Speech to text with WhisperKit, entirely on device. The model (Whisper
//  large-v3 turbo, ~630 MB, multilingual) and its tokenizer are downloaded
//  once into Application Support; after that nothing leaves the Mac.
//

import Foundation
import WhisperKit

actor DictationTranscriber {
  static let variant = "openai_whisper-large-v3-v20240930_turbo_632MB"

  nonisolated static var modelsRoot: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Matter/Models/WhisperKit", isDirectory: true)
  }

  /// Where `WhisperKit.download` puts the variant under `modelsRoot`.
  nonisolated static var modelFolder: URL {
    modelsRoot.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(variant)", isDirectory: true)
  }

  nonisolated static var isModelDownloaded: Bool {
    let encoder = modelFolder.appendingPathComponent("AudioEncoder.mlmodelc")
    return FileManager.default.fileExists(atPath: encoder.path)
  }

  private var whisper: WhisperKit?

  var isLoaded: Bool { whisper != nil }

  func download(progress: @escaping @Sendable (Double) -> Void) async throws {
    try FileManager.default.createDirectory(at: Self.modelsRoot, withIntermediateDirectories: true)
    _ = try await WhisperKit.download(
      variant: Self.variant,
      downloadBase: Self.modelsRoot,
      progressCallback: { progress($0.fractionCompleted) }
    )
  }

  /// Loads and prewarms the model. The first load on a Mac compiles it for
  /// the Neural Engine and can take a minute; later loads are quick.
  func load() async throws {
    guard whisper == nil else { return }
    let config = WhisperKitConfig(
      modelFolder: Self.modelFolder.path,
      tokenizerFolder: Self.modelsRoot,
      verbose: false,
      prewarm: true,
      load: true,
      download: false
    )
    whisper = try await WhisperKit(config)
  }

  /// Languages "Auto" chooses between. Whisper knows 99; left free it hears
  /// Italian as Portuguese or Spanish on short phrases.
  static let autoLanguages = ["it", "en"]

  /// `language` is an ISO code ("it", "en") or nil to detect between
  /// `autoLanguages`.
  func transcribe(_ samples: [Float], language: String?) async throws -> (text: String, language: String) {
    guard let whisper else { throw DictationError.modelNotReady }
    var resolved = language
    if resolved == nil {
      // Detection only reports its top guess. English is detected reliably;
      // anything outside the two is Italian misheard (pt, es, ca…).
      let detected = (try? await whisper.detectLangauge(audioArray: samples))?.language
      resolved = detected.flatMap { Self.autoLanguages.contains($0) ? $0 : nil } ?? Self.autoLanguages[0]
    }
    let options = DecodingOptions(
      task: .transcribe,
      language: resolved,
      temperature: 0,
      usePrefillPrompt: true,
      detectLanguage: false,
      skipSpecialTokens: true,
      withoutTimestamps: true,
      chunkingStrategy: .vad
    )
    let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
    let text = results.map(\.text).joined(separator: " ")
    return (Self.clean(text), resolved ?? Self.autoLanguages[0])
  }

  /// Whisper's habits on near-silence: subtitle credits and bracketed tags.
  private static func clean(_ text: String) -> String {
    var t = text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression)
    let hallucinations = ["sottotitoli a cura di", "sottotitoli creati dalla comunità", "thanks for watching", "grazie per la visione"]
    if hallucinations.contains(where: { t.lowercased().contains($0) }), t.count < 80 { t = "" }
    return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
