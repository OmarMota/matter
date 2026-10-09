//
//  VideoEditorWaveformCache.swift
//  Matter
//
//  Loudness peaks for the timeline's audio lane, one array per source asset (the
//  recording and every inserted video), keyed by URL so pieces cut from the same
//  asset share one read. Every audio track is mixed down to mono and reduced to the
//  peak of each `bucketsPerSecond` slice of source time.
//

import AVFoundation
import Combine
import Foundation

@MainActor
final class VideoEditorWaveformCache: ObservableObject {
  /// Peaks (0…1) per slice of source time, keyed by asset URL. An empty array means
  /// the asset has no audio.
  @Published private(set) var peaks: [URL: [Float]] = [:]

  nonisolated static let bucketsPerSecond: Double = 100

  private var inFlight: Set<URL> = []

  func peaks(for url: URL) -> [Float]? {
    peaks[url]
  }

  /// Read `url` unless it is cached or already being read.
  func ensureLoaded(for url: URL) {
    guard peaks[url] == nil, !inFlight.contains(url) else { return }
    inFlight.insert(url)

    Task { [weak self] in
      let result = await Self.read(url: url)
      guard let self else { return }
      peaks[url] = result
      inFlight.remove(url)
    }
  }

  /// The peaks for `url`, reading them now if they are not cached (export uses
  /// this so music ducking under the recording's audio never depends on
  /// whether the lane had drawn yet).
  func loadPeaks(for url: URL) async -> [Float] {
    if let cached = peaks[url] { return cached }
    let result = await Self.read(url: url)
    peaks[url] = result
    inFlight.remove(url)
    return result
  }

  /// Peak (0…1) over a span of source time, or nil before the asset is read.
  static func peak(in values: [Float], from start: TimeInterval, to end: TimeInterval) -> Float {
    guard !values.isEmpty else { return 0 }
    let first = max(0, min(values.count - 1, Int(start * bucketsPerSecond)))
    let last = max(first, min(values.count - 1, Int(end * bucketsPerSecond)))
    return values[first ... last].max() ?? 0
  }

  // MARK: - Reading

  private nonisolated static func read(url: URL) async -> [Float] {
    let asset = AVURLAsset(url: url)
    guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
          let duration = try? await asset.load(.duration)
    else { return [] }
    let seconds = CMTimeGetSeconds(duration)
    guard seconds.isFinite, seconds > 0 else { return [] }

    return await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(returning: readPeaks(asset: asset, tracks: tracks, seconds: seconds))
      }
    }
  }

  private nonisolated static func readPeaks(asset: AVAsset, tracks: [AVAssetTrack], seconds: TimeInterval) -> [Float] {
    let sampleRate = 8_000.0
    guard let reader = try? AVAssetReader(asset: asset) else { return [] }
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
        AVNumberOfChannelsKey: 1,
        AVSampleRateKey: sampleRate,
      ]
    )
    guard reader.canAdd(output) else { return [] }
    reader.add(output)
    guard reader.startReading() else { return [] }

    let samplesPerBucket = max(1, Int(sampleRate / bucketsPerSecond))
    var buckets = [Float](repeating: 0, count: Int((seconds * bucketsPerSecond).rounded(.up)) + 1)
    var sampleIndex = 0
    while let buffer = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      var length = 0
      var pointer: UnsafeMutablePointer<CChar>?
      guard CMBlockBufferGetDataPointer(
        block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer
      ) == kCMBlockBufferNoErr, let pointer else { continue }
      let count = length / MemoryLayout<Float>.size
      pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
        for offset in 0 ..< count {
          let bucket = sampleIndex / samplesPerBucket
          if bucket < buckets.count {
            buckets[bucket] = max(buckets[bucket], abs(samples[offset]))
          }
          sampleIndex += 1
        }
      }
    }
    guard reader.status != .failed else { return [] }

    // Normalise to the loudest moment so quiet recordings still read.
    let loudest = buckets.max() ?? 0
    guard loudest > 0.0001 else { return buckets.map { _ in 0 } }
    return buckets.map { min(1, $0 / loudest) }
  }
}
