//
//  VideoEditorSoundRenderer.swift
//  Matter
//
//  Renders one sound clip through Sound Studio's DSP, offline: the file is read
//  as mono 48 kHz Float, then
//
//    a preset   trimmed, analysed and re-made (SoundDSP.render), then mixed
//    Original   pitched by resampling, then mixed (SoundDSP.applyMix)
//
//  and finally given its boost (volume above 1, which the mixer cannot apply).
//  A re-made sound peaks where the original did, so switching presets does not
//  jump in loudness. Results are cached in the project, named by a hash of the
//  source file and every setting, so a setting that comes back is free.
//

import AVFoundation
import CryptoKit
import Foundation

nonisolated enum VideoEditorSoundRenderer {
  enum RenderError: LocalizedError {
    case unreadable(URL)
    case empty

    var errorDescription: String? {
      switch self {
      case .unreadable(let url): "Could not read the sound \(url.lastPathComponent)."
      case .empty: "The sound is empty."
      }
    }
  }

  /// Bump when the processing below changes, so old renders are not reused.
  static let version = 1
  /// Peak ceiling for boosted sounds, just under full scale.
  static let ceiling: Float = 0.989

  // MARK: - Cache

  /// Nil when the clip plays its file as it is. Otherwise a stable name for the
  /// render: the file's identity (size, date) plus every setting that shapes it.
  static func cacheKey(for clip: VideoEditorSoundClip, sourceURL: URL) -> String? {
    guard !clip.playsOriginalFile else { return nil }
    let attributes = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
    let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let effect = clip.effect ?? VideoEditorSoundEffect()
    let mix = effect.mix
    let parts: [String] = [
      "v\(version)", clip.file, "\(size)", String(format: "%.3f", modified),
      effect.variant,
      String(format: "%.2f|%.2f|%.2f|%.2f|%.2f|%.2f|%.2f",
             mix.pitch, mix.length, mix.brightness, mix.body, mix.space, mix.punch, mix.timbre),
      String(format: "%.3f", clip.boost),
    ]
    let digest = SHA256.hash(data: Data(parts.joined(separator: "#").utf8))
    return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// Render into `outputURL` unless a render with the same key is already there.
  /// Returns the rendered length in seconds.
  @discardableResult
  static func renderIfNeeded(
    _ clip: VideoEditorSoundClip,
    sourceURL: URL,
    outputURL: URL
  ) throws -> TimeInterval {
    if FileManager.default.fileExists(atPath: outputURL.path),
       let duration = fileDuration(outputURL) {
      return duration
    }
    let samples = try render(clip, sourceURL: sourceURL)
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try SoundDSP.wavData(samples).write(to: outputURL, options: .atomic)
    return Double(samples.count) / SoundDSP.rate
  }

  // MARK: - Processing

  static func render(_ clip: VideoEditorSoundClip, sourceURL: URL) throws -> [Float] {
    let input = try decodeMono(sourceURL)
    guard !input.isEmpty else { throw RenderError.empty }

    let peak = input.reduce(Float(0)) { max($0, abs($1)) }
    // Where the original peaks, dBFS: a re-made sound lands at the same level.
    let level = peak > 0.000_01 ? min(-0.1, 20 * log10(Double(peak))) : -1
    var output = process(input, effect: clip.effect ?? VideoEditorSoundEffect(), level: level)
    if output.isEmpty { output = input }

    if clip.boost > 1.0001 {
      let gain = Float(clip.boost)
      output = output.map { $0 * gain }
      let boostedPeak = output.reduce(Float(0)) { max($0, abs($1)) }
      if boostedPeak > ceiling {
        let scale = ceiling / boostedPeak
        output = output.map { $0 * scale }
      }
    }
    return output
  }

  /// The DSP chain on mono 48 kHz samples.
  static func process(_ input: [Float], effect: VideoEditorSoundEffect, level: Double) -> [Float] {
    let mix = effect.mix.dspMix(level: level)
    if let variant = effect.dspVariant {
      var take = SoundDSP.trim(input)
      if take.count < SoundDSP.hop * 4 { take = input }
      let analysis = SoundDSP.analyse(take)
      let rendered = SoundDSP.render(variant, take: take, analysis: analysis, mix: mix)
      guard !rendered.isEmpty else { return [] }
      return SoundDSP.applyMix(rendered, mix: mix)
    }
    guard !effect.mix.isNeutral(forOriginal: true) else { return input }
    var samples = input
    if abs(effect.mix.pitch) > 0.01 {
      // Like a tape: higher is also shorter, as Sound Studio's Clean does.
      samples = SoundDSP.resample(samples, factor: Float(pow(2, effect.mix.pitch / 12)))
    }
    guard !samples.isEmpty else { return [] }
    return SoundDSP.applyMix(samples, mix: mix)
  }

  // MARK: - Decoding

  /// Any file Core Audio reads (wav, mp3, m4a…), mixed to mono and resampled to
  /// `SoundDSP.rate`.
  static func decodeMono(_ url: URL) throws -> [Float] {
    let file: AVAudioFile
    do {
      file = try AVAudioFile(forReading: url)
    } catch {
      throw RenderError.unreadable(url)
    }
    let format = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    guard frames > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
    else { return [] }
    try file.read(into: buffer)
    guard let channels = buffer.floatChannelData else { throw RenderError.unreadable(url) }

    let count = Int(buffer.frameLength)
    let channelCount = Int(format.channelCount)
    var mono = [Float](repeating: 0, count: count)
    for channel in 0 ..< channelCount {
      let data = channels[channel]
      for index in 0 ..< count {
        mono[index] += data[index]
      }
    }
    if channelCount > 1 {
      let scale = 1 / Float(channelCount)
      mono = mono.map { $0 * scale }
    }
    if abs(format.sampleRate - SoundDSP.rate) > 0.5 {
      mono = SoundDSP.resample(mono, factor: Float(format.sampleRate / SoundDSP.rate))
    }
    return mono
  }

  static func fileDuration(_ url: URL) -> TimeInterval? {
    guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return nil }
    return Double(file.length) / file.fileFormat.sampleRate
  }
}
