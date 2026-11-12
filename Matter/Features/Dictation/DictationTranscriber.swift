//
//  DictationTranscriber.swift
//  Matter
//
//  Speech to text with WhisperKit, entirely on device. The model (Whisper
//  large-v3 turbo, ~630 MB, multilingual) and its tokenizer are downloaded
//  once into Application Support; after that nothing leaves the Mac.
//

import Accelerate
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

  func unload() { whisper = nil }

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

  /// What Whisper listens for unless the user adds more. Left free among
  /// its 99 languages it hears Italian as Portuguese or Spanish.
  static let defaultLanguages = ["it", "en"]

  /// The languages offered in Settings, by ISO code.
  static let supportedLanguages: [String: String] = [
    "it": "Italiano", "en": "English", "fr": "Français", "es": "Español", "de": "Deutsch",
    "pt": "Português", "nl": "Nederlands", "ro": "Română", "pl": "Polski", "ar": "العربية",
    "zh": "中文", "ja": "日本語", "ru": "Русский", "uk": "Українська", "tr": "Türkçe",
  ]

  /// Whisper reports only its top guess. One of the allowed languages is
  /// taken as is; anything else is an allowed one misheard (Italian heard
  /// as pt, es, ca…), so it stays with `fallback` — the language just
  /// before, or the first in the list.
  static func resolve(_ detected: String?, among languages: [String], fallback: String? = nil) -> String {
    if let detected, languages.contains(detected) { return detected }
    return fallback ?? languages.first ?? defaultLanguages[0]
  }

  /// `languages`: what may be spoken (see `resolve`); one means "always this".
  func transcribe(_ samples: [Float], languages: [String]) async throws -> (text: String, language: String) {
    guard let whisper else { throw DictationError.modelNotReady }
    var resolved = Self.resolve(nil, among: languages)
    if languages.count > 1 {
      let detected = (try? await whisper.detectLangauge(audioArray: samples))?.language
      resolved = Self.resolve(detected, among: languages)
    }
    // Timestamps on: a fast half-minute that fills Whisper's 224 tokens then
    // resumes from the last timestamp; without them the rest of the window
    // was skipped.
    let options = DecodingOptions(
      task: .transcribe,
      language: resolved,
      temperature: 0,
      usePrefillPrompt: true,
      detectLanguage: false,
      skipSpecialTokens: true,
      withoutTimestamps: false,
      chunkingStrategy: .vad
    )
    let results = try await whisper.transcribe(audioArray: Self.paddedForEnd(samples), decodeOptions: options)
    let text = results.flatMap(\.segments)
      .filter { !Self.isInventedClosing($0.text, from: Double($0.start), to: Double($0.end), in: samples) }
      .map(\.text).joined(separator: " ")
    return (Self.clean(text), resolved)
  }

  struct TimedSegment {
    var start: Double
    var end: Double
    var text: String
    var language: String
  }

  /// A whole recording with timestamps (meeting notes), in half-minute
  /// windows cut at pauses. Each window gets its own language: meetings
  /// switch between Italian and English, and one language forced on the
  /// whole call made Whisper translate the other into nonsense. Silent
  /// windows are skipped.
  func transcribeFile(_ url: URL, languages: [String]) async throws -> [TimedSegment] {
    guard let whisper else { throw DictationError.modelNotReady }
    let audio = Self.paddedForEnd(try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path))
    let chunks = try await VADAudioChunker()
      .chunkAll(audioArray: audio, maxChunkLength: WhisperKit.sampleRate * 30, decodeOptions: nil)
      .filter { Self.peak($0.audioSamples) > 0.01 }
    guard !chunks.isEmpty else { return [] }

    func options(_ language: String?) -> DecodingOptions {
      DecodingOptions(
        task: .transcribe,
        language: language,
        temperature: 0,
        usePrefillPrompt: true,
        detectLanguage: language == nil,
        skipSpecialTokens: true,
        withoutTimestamps: false,
        chunkingStrategy: ChunkingStrategy.none
      )
    }
    func run(_ indices: [Int], _ languageFor: (Int) -> String?) async -> [Result<[TranscriptionResult], Error>] {
      await whisper.transcribeWithOptions(
        audioArrays: indices.map { chunks[$0].audioSamples },
        decodeOptionsArray: indices.map { options(languageFor($0)) }
      )
    }

    // One language: every window in it. Several: Whisper names each
    // window's language while transcribing it; windows it put outside the
    // list are transcribed again in the language of the one before.
    let all = Array(chunks.indices)
    var results = await run(all) { _ in languages.count == 1 ? languages[0] : nil }
    var language = Array(repeating: languages.first ?? Self.defaultLanguages[0], count: chunks.count)
    if languages.count > 1 {
      var redo: [Int] = []
      var previous: String?
      for i in all {
        let heard = (try? results[i].get())?.first?.language
        language[i] = Self.resolve(heard, among: languages, fallback: previous)
        if heard != language[i] { redo.append(i) }
        previous = language[i]
      }
      if !redo.isEmpty {
        let again = await run(redo) { language[$0] }
        for (k, i) in redo.enumerated() { results[i] = again[k] }
      }
    }

    var segments: [TimedSegment] = []
    for i in all {
      guard case .success(let windows) = results[i] else { continue }
      let offset = Double(chunks[i].seekOffsetIndex) / Double(WhisperKit.sampleRate)
      let windowSegments = windows.flatMap(\.segments)
      // Whisper scores the whole half-minute, not each line, so a low score
      // used to throw away every sentence in it. Only what looks invented
      // goes: a repeating loop, or a few words that score low.
      let windowWords = windowSegments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
      for segment in windowSegments {
        guard segment.compressionRatio < 2.6 else { continue }
        if segment.avgLogprob <= -1.2, windowWords < 6 { continue }
        let text = Self.clean(segment.text)
        guard !text.isEmpty else { continue }
        segments.append(TimedSegment(
          start: Double(segment.start) + offset, end: Double(segment.end) + offset, text: text, language: language[i]
        ))
      }
    }
    segments.sort { $0.start < $1.start }
    return segments.filter { !Self.isInventedClosing($0.text, from: $0.start, to: $0.end, in: audio) }
  }

  /// Whisper stops a second before the end of the audio to avoid inventing
  /// text there, which cut off the last word. A second of silence moves
  /// that margin past the speech.
  private static func paddedForEnd(_ samples: [Float]) -> [Float] {
    samples + [Float](repeating: 0, count: WhisperKit.sampleRate)
  }

  private static func peak(_ samples: [Float]) -> Float {
    var peak: Float = 0
    vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
    return peak
  }

  /// A lone "Grazie." / "Thank you." is what Whisper writes over silence,
  /// at the end of a dictation and between its parts. Said for real, there
  /// is a voice under it: invented ones sit on audio below 0.01 RMS, speech
  /// is above 0.04.
  static func isInventedClosing(_ text: String, from start: Double, to end: Double, in samples: [Float]) -> Bool {
    let bare = clean(text).lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    guard ["grazie", "grazie a tutti", "grazie mille", "thank you", "thanks", "thank you very much", "ciao"].contains(bare)
    else { return false }
    return isQuiet(samples, from: start, to: end)
  }

  /// No tenth of a second between `start` and `end` loud enough for a voice.
  static func isQuiet(_ samples: [Float], from start: Double, to end: Double) -> Bool {
    let rate = Double(WhisperKit.sampleRate)
    let lower = max(0, min(samples.count, Int(start * rate)))
    let upper = max(lower, min(samples.count, Int(end * rate)))
    let window = WhisperKit.sampleRate / 10
    var i = lower
    while i < upper {
      let n = min(window, upper - i)
      var rms: Float = 0
      samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + i, 1, &rms, vDSP_Length(n)) }
      if rms > 0.02 { return false }
      i += window
    }
    return true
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
