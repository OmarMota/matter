//
//  DictationAudioRecorder.swift
//  Matter
//
//  Captures the default microphone as 16 kHz mono Float32 — the format
//  Whisper expects — and reports a live level for the widget. The tap runs on
//  the audio thread, so this type is not main-actor isolated.
//

import AVFoundation

nonisolated final class DictationAudioRecorder: @unchecked Sendable {
  static let sampleRate: Double = 16_000

  /// Called on the main queue with a 0…1 level, roughly 20 times a second.
  var onLevel: (@MainActor (Float) -> Void)?

  /// Called on the audio thread with every converted chunk (meeting notes
  /// stream to disk instead of keeping everything in memory).
  var onSamples: (([Float]) -> Void)?
  var keepsSamples = true

  private let engine = AVAudioEngine()
  private let lock = NSLock()
  private var samples: [Float] = []
  private var peakLevel: Float = 0
  private var isRunning = false

  func start() throws {
    lock.lock()
    samples.removeAll(keepingCapacity: true)
    peakLevel = 0
    lock.unlock()

    let input = engine.inputNode
    let inputFormat = input.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0,
          let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
    else { throw DictationError.microphoneUnavailable }

    input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
      self?.append(buffer, converter: converter, outputFormat: outputFormat)
    }
    engine.prepare()
    try engine.start()
    isRunning = true
  }

  /// Stops capture and returns everything recorded, plus the loudest level
  /// seen (to tell silence from speech).
  func stop() -> (samples: [Float], peak: Float) {
    if isRunning {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      isRunning = false
    }
    lock.lock()
    defer { lock.unlock() }
    return (samples, peakLevel)
  }

  private func append(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, outputFormat: AVAudioFormat) {
    let ratio = outputFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

    var consumed = false
    var error: NSError?
    converter.convert(to: out, error: &error) { _, status in
      if consumed { status.pointee = .noDataNow; return nil }
      consumed = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, let channel = out.floatChannelData?[0] else { return }
    let frames = Int(out.frameLength)
    let chunk = Array(UnsafeBufferPointer(start: channel, count: frames))

    var sum: Float = 0
    for s in chunk { sum += s * s }
    let rms = frames > 0 ? (sum / Float(frames)).squareRoot() : 0
    // Speech sits around 0.02–0.2 RMS; stretch that to fill the meter.
    let level = min(1, rms * 8)

    onSamples?(chunk)
    lock.lock()
    if keepsSamples { samples.append(contentsOf: chunk) }
    peakLevel = max(peakLevel, rms)
    lock.unlock()

    if let onLevel {
      DispatchQueue.main.async { onLevel(level) }
    }
  }
}

enum DictationError: LocalizedError {
  case microphoneUnavailable
  case microphoneDenied
  case modelNotReady
  case noSpeech

  var errorDescription: String? {
    switch self {
    case .microphoneUnavailable: return "No microphone available"
    case .microphoneDenied: return "Allow the microphone in System Settings"
    case .modelNotReady: return "Set up dictation in Matter first"
    case .noSpeech: return "No speech heard"
    }
  }
}
