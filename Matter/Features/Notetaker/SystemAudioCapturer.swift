//
//  SystemAudioCapturer.swift
//  Matter
//
//  The other side of a call: everything the Mac plays (Zoom, Meet, Teams…),
//  captured with ScreenCaptureKit as 16 kHz mono — Matter's own sounds
//  excluded. Uses the Screen Recording permission Matter already has; the
//  video side of the stream is a 2×2 placeholder that is thrown away.
//

import CoreMedia
import Foundation
import ScreenCaptureKit

nonisolated final class SystemAudioCapturer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private var stream: SCStream?
  private let queue = DispatchQueue(label: "com.omarmootamri.matter.notetaker.system-audio")
  private var onSamples: (([Float]) -> Void)?
  private var stopping = false
  private var restarts = 0
  /// Wall-clock start and samples handed on, to notice a gap in the stream.
  private var clockStart: Date?
  private var delivered = 0
  private static let sampleRate = 16_000

  func start(onSamples: @escaping ([Float]) -> Void) async throws {
    self.onSamples = onSamples
    stopping = false
    try await startStream()
  }

  private func startStream() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first else { throw NotetakerError.noDisplay }
    let filter = SCContentFilter(display: display, excludingWindows: [])

    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.excludesCurrentProcessAudio = true
    config.sampleRate = Self.sampleRate
    config.channelCount = 1
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    config.showsCursor = false

    let stream = SCStream(filter: filter, configuration: config, delegate: self)
    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    // A screen output keeps ScreenCaptureKit from logging every dropped frame.
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    self.stream = stream
  }

  func stop() async {
    stopping = true
    try? await stream?.stopCapture()
    stream = nil
    onSamples = nil
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio, sampleBuffer.isValid, let onSamples else { return }
    var blockBuffer: CMBlockBuffer?
    var bufferList = AudioBufferList()
    let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
      sampleBuffer,
      bufferListSizeNeededOut: nil,
      bufferListOut: &bufferList,
      bufferListSize: MemoryLayout<AudioBufferList>.size,
      blockBufferAllocator: nil,
      blockBufferMemoryAllocator: nil,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard status == noErr else { return }
    let buffers = UnsafeMutableAudioBufferListPointer(&bufferList)
    guard let first = buffers.first, let data = first.mData else { return }
    let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
    let samples = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
    onSamples(Self.silenceForGap(since: &clockStart, delivered: &delivered) + samples)
    delivered += samples.count
  }

  /// The stream went quiet for a while (it stopped and restarted, or the
  /// Mac dropped buffers): fill the gap with silence so this track stays
  /// lined up with the microphone.
  private static func silenceForGap(since clockStart: inout Date?, delivered: inout Int) -> [Float] {
    guard let start = clockStart else {
      clockStart = Date()
      return []
    }
    let expected = Int(Date().timeIntervalSince(start) * Double(sampleRate))
    let missing = expected - delivered
    guard missing > sampleRate / 2 else { return [] }
    delivered += missing
    return [Float](repeating: 0, count: missing)
  }

  /// A stream that dies mid-call (display change, sleep, a glitch) used to
  /// lose the rest of the other side. It's started again a few times.
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DiagnosticLogger.shared.logError(.recording, error, "Notetaker system audio stopped")
    queue.asyncAfter(deadline: .now() + 1) { [weak self] in
      guard let self, !self.stopping, self.onSamples != nil, self.restarts < 5 else { return }
      self.restarts += 1
      Task {
        do {
          try await self.startStream()
        } catch {
          DiagnosticLogger.shared.logError(.recording, error, "Notetaker couldn't restart system audio")
        }
      }
    }
  }
}

enum NotetakerError: LocalizedError {
  case noDisplay
  case nothingRecorded

  var errorDescription: String? {
    switch self {
    case .noDisplay: return "No display to capture audio from"
    case .nothingRecorded: return "Nothing was recorded"
    }
  }
}
