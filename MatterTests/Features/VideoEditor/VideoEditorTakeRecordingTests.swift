//
//  VideoEditorTakeRecordingTests.swift
//  MatterTests
//
//  Recording on the timeline, without a microphone: the Audio Producer's chain
//  (loudness to target, the room pulled down, high-pass, all steps off = the
//  take as recorded, foley peak-normalised), a take landing as a clip on the
//  armed track with its raw recording kept, and cleaning it again.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorTakeRecordingTests: XCTestCase {
  private var directory: URL!
  private let rate = VideoEditorTakeProcessor.rate

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorTakeRecordingTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  /// `lead` seconds of room hiss, then `seconds` of "speech": 180 Hz with
  /// harmonics in syllables, over the same hiss.
  private func take(lead: Double = 2.4, seconds: Double = 2, voice: Float = 0.08, hiss: Float = 0.003) -> [Float] {
    var seed: UInt32 = 7
    func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) * 2 - 1 }
    let n = Int((lead + seconds) * rate), start = Int(lead * rate)
    return (0 ..< n).map { i in
      var x = hiss * noise()
      if i >= start {
        let t = Double(i - start) / rate
        let syllable = Float(max(0, sin(2 * .pi * 3 * t)))
        x += voice * syllable * Float(sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 360 * t) + 0.25 * sin(2 * .pi * 2_400 * t))
      }
      return x
    }
  }

  private func rms(_ x: ArraySlice<Float>) -> Double { VideoEditorTakeProcessor.rmsDB(x) }

  // MARK: - Chain

  func testVoiceReachesItsLoudnessAndTheRoomGoesDown() {
    let x = take()
    let noise = 0.25 ... 2.05
    let podcast = VideoEditorTakeProcessor.process(x, preset: .podcast, noise: noise)
    XCTAssertEqual(VideoEditorTakeProcessor.loudness(podcast.samples) ?? 0, -16, accuracy: 1)
    XCTAssertLessThanOrEqual(VideoEditorTakeProcessor.peakDB(podcast.samples), -1.4)
    XCTAssertNotNil(podcast.room)

    let radio = VideoEditorTakeProcessor.process(x, preset: .radio, noise: noise)
    XCTAssertEqual(VideoEditorTakeProcessor.loudness(radio.samples) ?? 0, -14, accuracy: 1)

    // The room against the voice: further down after the chain.
    let room = { (y: [Float]) in self.rms(y[Int(0.5 * self.rate) ..< Int(2 * self.rate)]) }
    let speech = { (y: [Float]) in self.rms(y[Int(2.4 * self.rate)...]) }
    let before = speech(x) - room(x), after = speech(podcast.samples) - room(podcast.samples)
    XCTAssertGreaterThan(after - before, 8, "Noise reduction and gate pull the room down")
  }

  func testEveryStepOffIsTheTakeAsRecorded() {
    let x = take()
    let out = VideoEditorTakeProcessor.process(x, preset: .podcast, disabled: Set(VideoEditorTakeProcessor.Step.allCases))
    XCTAssertEqual(out.samples.count, x.count)
    XCTAssertLessThan(zip(out.samples, x).map { abs($0 - $1) }.max() ?? 1, 0.000_1)
  }

  func testHighPassTakesTheRumbleAndFoleyIsPeakNormalised() {
    let rumble = (0 ..< Int(rate)).map { Float(0.3 * sin(2 * .pi * 30 * Double($0) / rate)) }
    let out = VideoEditorTakeProcessor.process(rumble, preset: .podcast, disabled: [.noise, .gate, .deEss, .eq, .compressor, .loudness])
    XCTAssertLessThan(rms(out.samples[Int(0.2 * rate)...]) - rms(rumble[Int(0.2 * rate)...]), -12)

    let knock = take(lead: 0.5, seconds: 0.4, voice: 0.2)
    let foley = VideoEditorTakeProcessor.process(knock, preset: .clean)
    XCTAssertEqual(VideoEditorTakeProcessor.peakDB(foley.samples), -1, accuracy: 0.3)
    XCTAssertEqual(VideoEditorTakeProcessor.Step.steps(for: .foley).contains(.eq), false)
  }

  // MARK: - Takes on the timeline

  func testATakeLandsOnTheArmedTrackWithItsRawRecording() async throws {
    let (state, project) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 15, characters: "r", modifiers: []), .record)
    XCTAssertEqual(state.recordTarget, VideoEditorSoundTrack.voiceID)
    XCTAssertEqual(state.effectiveRecordPreset, .podcast)

    let samples = take()
    let count = state.soundClips.count
    let clip = try await state.addRecordedTake(
      samples, playIndex: Int(2.4 * rate), duration: 1.5, at: 1.0,
      track: VideoEditorSoundTrack.voiceID, preset: .podcast, noise: 0.25 ... 2.05
    )
    XCTAssertEqual(state.soundClips.count, count + 1)
    XCTAssertEqual(clip.trackID, "voice")
    XCTAssertEqual(clip.kind, "voice")
    XCTAssertEqual(clip.duration, 1.5, accuracy: 0.01)
    let info = try XCTUnwrap(clip.take)
    XCTAssertEqual(info.rawOffset, 2.4, accuracy: 0.001)
    XCTAssertNotNil(info.noise)
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.directoryURL.appendingPathComponent(info.raw).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.directoryURL.appendingPathComponent(clip.file).path))
    XCTAssertEqual(try XCTUnwrap(state.soundSequenceRange(for: clip)).lowerBound, 1.0, accuracy: 0.01, "On its frame")
    XCTAssertEqual(state.laneMix.level(ofTrack: "voice"), 1, "The voice is not 10 dB down like the clicks")

    // Foley onto an effect track: the foley presets.
    state.recordTarget = "clicks"
    XCTAssertEqual(state.recordKind, .foley)
    XCTAssertEqual(state.effectiveRecordPreset, .clean)
    let foley = try await state.addRecordedTake(
      take(lead: 0.3, seconds: 0.5), playIndex: Int(0.3 * rate), duration: 0.5, at: 2,
      track: "clicks", preset: .clean, noise: nil
    )
    XCTAssertEqual(foley.trackID, "clicks")
    XCTAssertEqual(foley.kind, "foley")

    // Nothing recording: Esc passes on, R is taken.
    state.clearSoundSelection()
    XCTAssertFalse(state.perform(.deselect))
  }

  func testTheAudioProducerCleansTheTakeAgainInOneUndo() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let clip = try await state.addRecordedTake(
      take(), playIndex: Int(2.4 * rate), duration: 1.5, at: 1.0,
      track: VideoEditorSoundTrack.voiceID, preset: .podcast, noise: 0.25 ... 2.05
    )
    state.openAudioProducer(for: clip.id)
    XCTAssertTrue(state.isRecordPanelOpen)
    XCTAssertEqual(state.producerTake?.id, clip.id)

    try await state.reprocessTake(id: clip.id, preset: .radio, disabled: [.gate])
    let again = try XCTUnwrap(state.soundClips.first { $0.id == clip.id })
    XCTAssertNotEqual(again.file, clip.file, "A new file, so nothing cached plays the old one")
    XCTAssertEqual(again.take?.preset, .radio)
    XCTAssertEqual(again.take?.disabled, [.gate])
    XCTAssertEqual(again.duration, clip.duration, accuracy: 0.01)

    state.undo()
    XCTAssertEqual(state.soundClips.first { $0.id == clip.id }?.file, clip.file)
  }
}
