//
//  DictationAudioRecorder.swift
//  Matter
//
//  Captures the microphone as 16 kHz mono Float32 — the format Whisper
//  expects — and reports a live level for the widget. Samples arrive on a
//  capture queue, so this type is not main-actor isolated.
//
//  It listens through the Mac's own microphone when there is one. Opening a
//  Bluetooth headset's mic (or merely keeping an AVAudioEngine input bound to
//  it) drops the headset into call mode: music turns mono 16 kHz and quiet.
//  A capture session aimed straight at the built-in mic never touches the
//  headset, and it is thrown away on stop.
//

import AVFoundation
import CoreAudio

nonisolated final class DictationAudioRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
  static let sampleRate: Double = 16_000

  /// Called on the main queue with a 0…1 level, roughly 20 times a second.
  var onLevel: (@MainActor (Float) -> Void)?

  /// Called on the capture queue with every chunk (meeting notes stream to
  /// disk instead of keeping everything in memory).
  var onSamples: (([Float]) -> Void)?
  var keepsSamples = true

  /// Called once on the main queue when the microphone delivers real
  /// sound. Right after opening, the built-in mic hands over a few hundred
  /// milliseconds of pure zeros: anything said then is lost.
  var onFirstSound: (@MainActor () -> Void)?
  private var heardSound = false

  private let queue = DispatchQueue(label: "com.omarmootamri.matter.dictation.audio", qos: .userInitiated)
  private var session: AVCaptureSession?
  private let lock = NSLock()
  private var samples: [Float] = []
  private var peakLevel: Float = 0
  // Capture buffers come ~90 times a second; the meter only needs ~20.
  private var pendingLevel: Float = 0
  private var lastLevelSent: CFTimeInterval = 0

  func start() throws {
    lock.lock()
    samples.removeAll(keepingCapacity: true)
    peakLevel = 0
    heardSound = false
    lock.unlock()

    guard let device = Self.preferredMicrophone(),
          let input = try? AVCaptureDeviceInput(device: device)
    else { throw DictationError.microphoneUnavailable }
    let session = AVCaptureSession()
    let output = AVCaptureAudioDataOutput()
    output.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: Self.sampleRate,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: true,
      AVLinearPCMIsBigEndianKey: false,
    ]
    output.setSampleBufferDelegate(self, queue: queue)
    guard session.canAddInput(input), session.canAddOutput(output) else { throw DictationError.microphoneUnavailable }
    session.addInput(input)
    session.addOutput(output)
    session.startRunning()
    guard session.isRunning else { throw DictationError.microphoneUnavailable }
    self.session = session
  }

  /// Stops capture and returns everything recorded, plus the loudest level
  /// seen (to tell silence from speech).
  func stop() -> (samples: [Float], peak: Float) {
    if let session {
      session.stopRunning()
      self.session = nil
      queue.sync {}  // let buffers already handed to the queue land first
    }
    lock.lock()
    defer { lock.unlock() }
    return (samples, peakLevel)
  }

  /// The Mac's built-in microphone, else whatever the system uses (a Mac mini
  /// has none built in).
  private static func preferredMicrophone() -> AVCaptureDevice? {
    let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
      .devices.first { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) && $0.isConnected }
    return builtIn ?? AVCaptureDevice.default(for: .audio)
  }

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
    let frames = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
    guard frames > 0 else { return }
    var chunk = [Float](repeating: 0, count: frames)
    let status = chunk.withUnsafeMutableBytes { raw in
      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: raw.baseAddress!)
    }
    guard status == kCMBlockBufferNoErr else { return }

    var sum: Float = 0
    for s in chunk { sum += s * s }
    let rms = (sum / Float(frames)).squareRoot()
    // Speech sits around 0.02–0.2 RMS; stretch that to fill the meter.
    let level = min(1, rms * 8)

    onSamples?(chunk)
    lock.lock()
    if keepsSamples { samples.append(contentsOf: chunk) }
    peakLevel = max(peakLevel, rms)
    let firstSound = !heardSound && rms > 0
    if firstSound { heardSound = true }
    lock.unlock()
    if firstSound, let onFirstSound { DispatchQueue.main.async { onFirstSound() } }

    pendingLevel = max(pendingLevel, level)
    let now = CACurrentMediaTime()
    if let onLevel, now - lastLevelSent >= 0.05 {
      let sent = pendingLevel
      pendingLevel = 0
      lastLevelSent = now
      DispatchQueue.main.async { onLevel(sent) }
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
