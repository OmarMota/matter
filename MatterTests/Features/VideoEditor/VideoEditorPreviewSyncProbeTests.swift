//
//  VideoEditorPreviewSyncProbeTests.swift
//  MatterTests
//
//  Measures what the PREVIEW plays, not what the maths says: the editor builds
//  the very player item it hands AVPlayer (`makePreviewItemForMeasurement`:
//  one composition, picture and every sound on the same item clock, plus its
//  audio mix), and this harness decodes that item offline — the frames and the
//  mixed audio — then finds the visual events and the sound onsets and reports
//  the offset between them.
//
//  The synthetic project flashes white on the exact frames its clicks are
//  placed on, so the offset is audible-vs-visible, not audio-vs-number. The
//  recorder bundle (MATTER_TEST_PROJECT_BUNDLE, e.g. Library_Components/videos/
//  sentence-filter.matter) reports each click's onset against its clip start.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorPreviewSyncProbeTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorPreviewSyncProbeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  /// Flashes at 1.0, 2.5 and 3.5 s, a click on each. Plain, then cut and sped up.
  func testPreviewPlaysEachClickOnItsFlash() async throws {
    let fps: Int32 = 30
    let flashes: [Int] = [30, 75, 105]
    let state = try await makeFlashProject(fps: fps, flashFrames: flashes, duration: 5)

    let plain = try await measure(state)
    XCTAssertEqual(plain.count, 3)
    Self.report("plain: \(plain.map { String(format: "%+.2f ms", $0 * 1000) })")
    for offset in plain { XCTAssertLessThan(abs(offset), 0.010) }

    // Cut the first half second, close up, play 0…1 s of what is left at 2x.
    state.updateClip(id: state.clips[0].id, sourceStart: 0.5)
    state.removeAllGaps()
    _ = state.addSpeed(range: 0 ... 1, rate: 2)
    let edited = try await measure(state)
    Self.report("trimmed + 2x: \(edited.map { String(format: "%+.2f ms", $0 * 1000) })")
    XCTAssertEqual(edited.count, 3)
    for offset in edited { XCTAssertLessThan(abs(offset), 0.010) }
  }

  /// The recorder's own bundle: every click's onset in the preview mix against
  /// its clip start (the timings the timeline draws).
  func testRecorderBundlePreviewOnsetsMatchClipStarts() async throws {
    guard let path = ProcessInfo.processInfo.environment["MATTER_TEST_PROJECT_BUNDLE"] else {
      throw XCTSkip("Set MATTER_TEST_PROJECT_BUNDLE to a .matter bundle")
    }
    let store = VideoEditorProjectStore(rootDirectory: directory.appendingPathComponent("Projects", isDirectory: true))
    let project = try await store.importBundle(at: URL(fileURLWithPath: path))
    let state = VideoEditorState(url: project.videoURL, project: project)
    await state.loadMetadata()
    await state.awaitSoundRenders()

    let item = try await state.makePreviewItemForMeasurement()
    let rate = 48_000.0
    let samples = try await Self.mixedAudio(of: item, rate: rate)
    var offsets: [Double] = []
    for clip in state.effectSounds where !clip.isMuted {
      guard let start = state.soundOutputStart(for: clip),
            let onset = Self.onset(in: samples, rate: rate, near: start)
      else { continue }
      offsets.append(onset - start)
    }
    let worst = offsets.map(abs).max() ?? 0
    Self.report("\(URL(fileURLWithPath: path).lastPathComponent): \(offsets.count) sounds, "
      + "mean \(String(format: "%+.2f", offsets.reduce(0, +) / Double(max(1, offsets.count)) * 1000)) ms, "
      + "worst \(String(format: "%.2f", worst * 1000)) ms")
    XCTAssertFalse(offsets.isEmpty)
    XCTAssertLessThan(worst, 0.010)
  }

  // MARK: - Probe

  /// Printed, and appended to $MATTER_SYNC_PROBE_REPORT when set (the console
  /// of a test run is not easy to read headless).
  static func report(_ line: String) {
    print("[sync-probe] \(line)")
    guard let path = ProcessInfo.processInfo.environment["MATTER_SYNC_PROBE_REPORT"] else { return }
    let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try? (old + line + "\n").write(toFile: path, atomically: true, encoding: .utf8)
  }

  /// Offset (seconds, + = sound late) of each click's onset from its flash.
  private func measure(_ state: VideoEditorState) async throws -> [Double] {
    let item = try await state.makePreviewItemForMeasurement()
    let flashes = try await Self.flashTimes(of: item.asset)
    let rate = 48_000.0
    let samples = try await Self.mixedAudio(of: item, rate: rate)
    return flashes.compactMap { flash in
      Self.onset(in: samples, rate: rate, near: flash).map { $0 - flash }
    }
  }

  /// Presentation times of the bright frames in the item's video.
  static func flashTimes(of asset: AVAsset) async throws -> [TimeInterval] {
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
    ])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    var times: [TimeInterval] = []
    var wasBright = false
    while let buffer = output.copyNextSampleBuffer() {
      guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { continue }
      CVPixelBufferLockBaseAddress(pixels, .readOnly)
      let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(pixels)
      let centre = base[(CVPixelBufferGetHeight(pixels) / 2) * row + (CVPixelBufferGetWidth(pixels) / 2) * 4 + 1]
      CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
      let bright = centre > 128
      if bright, !wasBright {
        times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer)))
      }
      wasBright = bright
    }
    return times
  }

  /// The item's audio, mixed through its own audio mix, mono.
  static func mixedAudio(of item: AVPlayerItem, rate: Double) async throws -> [Float] {
    let tracks = try await item.asset.loadTracks(withMediaType: .audio)
    let reader = try AVAssetReader(asset: item.asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
      AVNumberOfChannelsKey: 1,
      AVSampleRateKey: rate,
    ])
    output.audioMix = item.audioMix
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    var samples: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      var length = 0
      var pointer: UnsafeMutablePointer<CChar>?
      _ = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
      guard let pointer else { continue }
      pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
        samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: length / 4))
      }
    }
    return samples
  }

  /// First sample, near `time`, that rises past a third of the local peak after
  /// 3 ms of relative quiet: the attack, not the tail of a sound before it.
  static func onset(in samples: [Float], rate: Double, near time: TimeInterval) -> TimeInterval? {
    let from = max(0, Int((time - 0.04) * rate))
    let to = min(samples.count, Int((time + 0.12) * rate))
    guard to > from else { return nil }
    let peak = samples[from ..< to].map(abs).max() ?? 0
    guard peak > 0.001 else { return nil }
    let threshold = peak / 3
    let quiet = Int(0.003 * rate)
    // The quiet stretch ends 1 ms before the crossing: the attack's own first
    // samples rise inside that millisecond.
    let lead = Int(0.001 * rate)
    for index in from ..< to where abs(samples[index]) >= threshold {
      let end = max(from, index - lead)
      let before = samples[max(from, end - quiet) ..< end].map(abs).max() ?? 0
      if before < threshold / 2 { return Double(index) / rate }
    }
    return nil
  }

  // MARK: - Fixture

  private func makeFlashProject(fps: Int32, flashFrames: [Int], duration: TimeInterval) async throws -> VideoEditorState {
    let bundle = directory.appendingPathComponent("flash.matter", isDirectory: true)
    try FileManager.default.createDirectory(at: bundle.appendingPathComponent("sounds"), withIntermediateDirectories: true)
    try await Self.writeFlashVideo(to: bundle.appendingPathComponent("video.mov"), fps: fps, flashFrames: Set(flashFrames), duration: duration)
    var sounds: [String] = []
    for (index, frame) in flashFrames.enumerated() {
      let file = "sounds/s\(index)-click.wav"
      try SoundDSP.wavData(VideoEditorProjectSoundsTests.click()).write(to: bundle.appendingPathComponent(file))
      let start = Double(frame) / Double(fps)
      sounds.append(#"{"id":"s\#(index)","name":"Click","kind":"click","file":"\#(file)","start":\#(start)}"#)
    }
    let json = #"{"kind":"matter.video-project","version":1,"title":"Flash","video":"video.mov","duration":\#(duration),"sounds":[\#(sounds.joined(separator: ","))],"music":null}"#
    try Data(json.utf8).write(to: bundle.appendingPathComponent("project.json"))
    let store = VideoEditorProjectStore(rootDirectory: directory.appendingPathComponent("Projects", isDirectory: true))
    let project = try await store.importBundle(at: bundle)
    let state = VideoEditorState(url: project.videoURL, project: project)
    await state.loadMetadata()
    return state
  }

  static func writeFlashVideo(to url: URL, fps: Int32, flashFrames: Set<Int>, duration: TimeInterval) async throws {
    let size = 64
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferWidthKey as String: size, kCVPixelBufferHeightKey as String: size,
    ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0 ..< Int(duration * Double(fps)) {
      while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
      guard let buffer else { throw NSError(domain: "flash", code: 1) }
      CVPixelBufferLockBaseAddress(buffer, [])
      memset(CVPixelBufferGetBaseAddress(buffer), flashFrames.contains(frame) ? 255 : 0, CVPixelBufferGetDataSize(buffer))
      CVPixelBufferUnlockBaseAddress(buffer, [])
      XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
  }
}
