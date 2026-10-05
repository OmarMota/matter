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

  func start(onSamples: @escaping ([Float]) -> Void) async throws {
    self.onSamples = onSamples
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first else { throw NotetakerError.noDisplay }
    let filter = SCContentFilter(display: display, excludingWindows: [])

    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.excludesCurrentProcessAudio = true
    config.sampleRate = 16_000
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
    onSamples(samples)
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DiagnosticLogger.shared.logError(.recording, error, "Notetaker system audio stopped")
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
