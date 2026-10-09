//
//  VideoEditorSoundSyncAndDuckingTests.swift
//  MatterTests
//
//  Round two of video projects: a sound lands in the file on its exact sample
//  and is drawn on its exact x; drags snap to 1/60 s; the music ducks under
//  the sounds (planned dips, ramps, and in the exported audio); audio can be
//  added to a project; ⌫ deletes the selected sound; the safe-area guides'
//  geometry and settings.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorSoundSyncAndDuckingTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSoundSyncAndDuckingTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Sync

  func testExportedSoundStartsOnItsExactSampleAfterTrimAndSpeed() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, includeMusic: false)
    state.updateSound(id: "s001") { $0.isMuted = true }
    // Cut the first second and close up, then play the first second of what is
    // left at 2x: the click at source 3.0 lands at 2.0 - 0.5 = 1.5 s.
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    state.removeAllGaps()
    _ = state.addSpeed(range: 0 ... 1, rate: 2)
    let click = try XCTUnwrap(state.soundClips.first { $0.id == "s002" })
    let expected = try XCTUnwrap(state.soundOutputStart(for: click))
    XCTAssertEqual(expected, 1.5, accuracy: 0.001)

    // The composition places it on that time, to the sample.
    let placement = try XCTUnwrap(state.soundPlacements().first { $0.clipID == "s002" })
    XCTAssertEqual(placement.outputStart, expected, accuracy: 0.000_01)

    var settings = state.exportSettings
    settings.format = .audioM4A
    state.updateExportSettings(settings)
    let output = directory.appendingPathComponent("sync.m4a")
    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
    let rate = 48_000.0
    let samples = try await VideoEditorProjectSoundsTests.readMono(AVURLAsset(url: output), rate: rate)
    let onset = try XCTUnwrap(samples.firstIndex { abs($0) > 0.05 })
    // AAC adds no offset AVFoundation does not trim; allow 2 ms for its filter.
    XCTAssertEqual(Double(onset) / rate, expected, accuracy: 0.002)
  }

  func testLaneDrawsEachSoundOnTheSameAxisAsThePlayhead() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, includeMusic: false)
    let width: CGFloat = 1234
    for clip in state.soundClips {
      let start = try XCTUnwrap(state.soundSequenceStart(for: clip))
      // The block's left edge is the start itself, not a centred icon.
      XCTAssertEqual(try XCTUnwrap(state.soundSequenceRange(for: clip)).lowerBound, start, accuracy: 0.000_001)
      let x = VideoTimelineView.x(for: start, timelineWidth: width, state: state)
      XCTAssertEqual(
        CMTimeGetSeconds(VideoTimelineView.time(atX: x, timelineWidth: width, state: state)),
        start,
        accuracy: 1.0 / 600
      )
    }
  }

  func testDragsSnapToSixtiethsUnlessFree() {
    XCTAssertEqual(VideoEditorSoundLaneView.snappedStart(1.0091, free: false), 61.0 / 60, accuracy: 0.000_001)
    XCTAssertEqual(VideoEditorSoundLaneView.snappedStart(2.004, free: false), 2, accuracy: 0.000_001)
    XCTAssertEqual(VideoEditorSoundLaneView.snappedStart(2.004, free: true), 2.004, accuracy: 0.000_001)
    XCTAssertEqual(VideoEditorSoundLaneView.snappedStart(-1, free: false), 0)
  }

  // MARK: - Ducking plan

  func testCloseSoundsShareOneDipAndFarOnesDoNot() {
    let ducking = VideoEditorDucking.default // attack 40 ms, hold 250, release 250
    let dips = VideoEditorDuckingPlanner.dips(
      triggers: [1.0 ... 1.05, 1.3 ... 1.35, 1.6 ... 1.62, 5.0 ... 5.1],
      ducking: ducking
    )
    XCTAssertEqual(dips.count, 2, "A burst of clicks is one dip, a sound 3 s later is another")
    XCTAssertEqual(dips[0].lowerBound, 1.0, accuracy: 0.000_1)
    XCTAssertEqual(dips[0].upperBound, 1.87, accuracy: 0.000_1)

    let envelope = VideoEditorDuckingPlanner.envelope(triggers: [2.0 ... 2.1], ducking: ducking)
    let low = ducking.gain
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 1.0, in: envelope), 1, accuracy: 0.000_1)
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 1.96, in: envelope), 1, accuracy: 0.000_1)
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 1.98, in: envelope), (1 + low) / 2, accuracy: 0.001, "Halfway down the attack")
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 2.0, in: envelope), low, accuracy: 0.000_1, "Down when the sound lands")
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 2.3, in: envelope), low, accuracy: 0.000_1, "Held")
    XCTAssertEqual(VideoEditorDuckingPlanner.gain(at: 2.6, in: envelope), 1, accuracy: 0.000_1, "Back after the release")
    XCTAssertEqual(low, pow(10, -8.0 / 20), accuracy: 0.000_1)

    var off = ducking
    off.isEnabled = false
    XCTAssertTrue(VideoEditorDuckingPlanner.envelope(triggers: [2.0 ... 2.1], ducking: off).isEmpty)
  }

  func testLoudRegionsBridgeWordsAndIgnoreBlips() {
    // 20 buckets per second: speech 1.0–1.5 and 1.7–2.0 (a short pause), a blip at 4.0.
    var peaks = [Float](repeating: 0.02, count: 120)
    for index in 20 ..< 30 { peaks[index] = 0.6 }
    for index in 34 ..< 40 { peaks[index] = 0.5 }
    peaks[80] = 0.9
    let regions = VideoEditorDuckingPlanner.loudRegions(peaks: peaks, bucketsPerSecond: 20)
    XCTAssertEqual(regions.count, 1)
    XCTAssertEqual(regions[0].lowerBound, 1.0, accuracy: 0.001)
    XCTAssertEqual(regions[0].upperBound, 2.0, accuracy: 0.001)
  }

  func testRampsCombineVolumeFadesAndDucking() {
    let envelope = VideoEditorDuckingPlanner.envelope(triggers: [3.0 ... 3.1], ducking: .default)
    let gain = VideoEditorSoundComposer.Gain(volume: 0.5, fadeIn: 1, fadeOut: 1, envelope: envelope)
    let ramps = VideoEditorSoundComposer.volumeRamps(start: 0, length: 10, gain: gain)
    XCTAssertEqual(ramps.first?.start ?? -1, 0, accuracy: 0.000_1)
    XCTAssertEqual(ramps.first?.from ?? -1, 0, accuracy: 0.000_1, "Fades in from silence")
    XCTAssertEqual(ramps.last?.end ?? -1, 10, accuracy: 0.000_1)
    XCTAssertEqual(ramps.last?.to ?? -1, 0, accuracy: 0.000_1)
    for (a, b) in zip(ramps, ramps.dropFirst()) {
      XCTAssertEqual(a.end, b.start, accuracy: 0.000_001, "Contiguous, never overlapping")
    }
    func volume(at time: TimeInterval) -> Float {
      guard let ramp = ramps.first(where: { $0.start <= time && time <= $0.end }) else { return -1 }
      let progress = Float((time - ramp.start) / max(0.000_001, ramp.end - ramp.start))
      return ramp.from + (ramp.to - ramp.from) * progress
    }
    XCTAssertEqual(volume(at: 2), 0.5, accuracy: 0.001)
    XCTAssertEqual(volume(at: 3.2), 0.5 * Float(VideoEditorDucking.default.gain), accuracy: 0.001)

    let plain = VideoEditorSoundComposer.volumeRamps(start: 1, length: 0.1, gain: .init(volume: 0.7, fadeIn: 0, fadeOut: 0))
    XCTAssertEqual(plain, [.init(start: 1, end: 1.1, from: 0.7, to: 0.7, isFirst: true)])
  }

  func testOldClipsDecodeWithDuckingOnAndValuesAreClamped() throws {
    let json = #"{"id":"m","file":"music.mp3","anchor":"output","start":0}"#
    let clip = try JSONDecoder().decode(VideoEditorSoundClip.self, from: Data(json.utf8))
    XCTAssertEqual(clip.ducking, .default)
    let wild = VideoEditorDucking(isEnabled: true, depth: -60, attack: 9, hold: -1, release: 0, followsVideoAudio: false).clamped
    XCTAssertEqual(wild.depth, -24)
    XCTAssertEqual(wild.attack, VideoEditorDucking.attackRange.upperBound)
    XCTAssertEqual(wild.hold, 0)
    XCTAssertEqual(wild.release, VideoEditorDucking.releaseRange.lowerBound)
  }

  // MARK: - Ducking in the file

  func testExportedMusicDipsUnderTheClick() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, musicSeconds: 4)
    state.updateSound(id: "s001") { $0.isMuted = true }
    let music = try XCTUnwrap(state.musicSounds.first)
    XCTAssertTrue(music.ducking.isEnabled, "On by default")
    XCTAssertFalse(state.duckingEnvelope(for: music).isEmpty)

    func exportRMS() async throws -> (steady: Float, ducked: Float) {
      var settings = state.exportSettings
      settings.format = .audioM4A
      state.updateExportSettings(settings)
      let output = directory.appendingPathComponent("duck-\(UUID().uuidString).m4a")
      try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
      let samples = try await VideoEditorProjectSoundsTests.readMono(AVURLAsset(url: output))
      func rms(_ from: Double, _ to: Double) -> Float {
        let slice = samples[Int(from * 8_000) ..< Int(to * 8_000)]
        return sqrt(slice.map { $0 * $0 }.reduce(0, +) / Float(slice.count))
      }
      // Music is 0.3 × a 0.4 tone; the click at 3.0 lasts 80 ms, then the hold.
      return (rms(2.0, 2.5), rms(3.12, 3.3))
    }

    let ducked = try await exportRMS()
    XCTAssertEqual(Double(ducked.ducked / ducked.steady), VideoEditorDucking.default.gain, accuracy: 0.06)

    state.setDucking(id: music.id) { $0.isEnabled = false }
    let flat = try await exportRMS()
    XCTAssertEqual(Double(flat.ducked / flat.steady), 1, accuracy: 0.06)
  }

  // MARK: - Adding audio, keys, title

  func testAddedMusicAndSoundAreCopiedIntoTheProject() async throws {
    let (state, project) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, includeMusic: false)
    let file = directory.appendingPathComponent("Bed.wav")
    try SoundDSP.wavData(VideoEditorProjectSoundsTests.tone(seconds: 1.5)).write(to: file)

    let music = try state.addMusic(from: file)
    XCTAssertEqual(music.anchor, .output)
    XCTAssertEqual(music.start, 0)
    XCTAssertGreaterThan(music.fadeIn, 0)
    XCTAssertEqual(music.duration, 1.5, accuracy: 0.01)
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.fileURL(for: music).path))
    XCTAssertNotEqual(project.fileURL(for: music), file)

    state.seek(to: CMTime(seconds: 2, preferredTimescale: 600))
    let sound = try state.addSound(from: file, atSequence: 2)
    XCTAssertEqual(sound.anchor, .source)
    XCTAssertEqual(sound.start, 2, accuracy: 0.001)
    XCTAssertNotEqual(sound.file, music.file, "A second copy gets its own name")
    XCTAssertEqual(state.selectedSoundId, sound.id)

    // ⌫ deletes the selected sound, and undo brings it back.
    XCTAssertTrue(state.perform(.deleteSelection))
    XCTAssertFalse(state.soundClips.contains { $0.id == sound.id })
    state.undo()
    XCTAssertTrue(state.soundClips.contains { $0.id == sound.id })

    XCTAssertThrowsError(try state.addSound(from: directory.appendingPathComponent("missing.wav"), atSequence: 0))
    XCTAssertEqual(state.displayTitle, "Test demo")
  }

  func testPlainVideosCannotTakeAudio() async throws {
    let url = try await VideoEditorTestVideo.make(in: directory, named: "plain.mov")
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    XCTAssertThrowsError(try state.addMusic(from: url))
    XCTAssertEqual(state.displayTitle, "plain.mov")
  }

  // MARK: - Guides

  func testSafeAreaAndSocialCropGeometry() {
    let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    func assertRect(_ rect: CGRect, _ expected: CGRect, line: UInt = #line) {
      XCTAssertEqual(rect.minX, expected.minX, accuracy: 0.001, line: line)
      XCTAssertEqual(rect.minY, expected.minY, accuracy: 0.001, line: line)
      XCTAssertEqual(rect.width, expected.width, accuracy: 0.001, line: line)
      XCTAssertEqual(rect.height, expected.height, accuracy: 0.001, line: line)
    }
    assertRect(VideoEditorGuideGeometry.safeRect(in: frame, fraction: 0.9), CGRect(x: 96, y: 54, width: 1728, height: 972))
    assertRect(VideoEditorGuideGeometry.safeRect(in: frame, fraction: 0.8), CGRect(x: 192, y: 108, width: 1536, height: 864))
    let vertical = VideoEditorGuideGeometry.cropRect(in: frame, aspect: 9.0 / 16.0)
    XCTAssertEqual(vertical.height, 1080, accuracy: 0.001)
    XCTAssertEqual(vertical.width, 607.5, accuracy: 0.001)
    XCTAssertEqual(vertical.midX, 960, accuracy: 0.001)
    let portrait = VideoEditorGuideGeometry.cropRect(in: CGRect(x: 0, y: 0, width: 1080, height: 1920), aspect: 4.0 / 5.0)
    XCTAssertEqual(portrait.width, 1080, accuracy: 0.001)
    XCTAssertEqual(portrait.height, 1350, accuracy: 0.001)
    XCTAssertEqual(VideoEditorGuideGeometry.pixelCentre(10.3, scale: 2), 10.25, accuracy: 0.000_1)
  }

  func testGuideChoiceIsRemembered() throws {
    let suite = "VideoEditorGuideSettingsTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let first = VideoEditorGuideSettings(defaults: defaults)
    XCTAssertFalse(first.isVisible)
    XCTAssertEqual(first.layers, .defaultLayers)
    first.toggle(.social9x16)
    XCTAssertTrue(first.isVisible, "Picking a layer shows the guides")
    first.toggle(.centre)

    let second = VideoEditorGuideSettings(defaults: defaults)
    XCTAssertTrue(second.isVisible)
    XCTAssertEqual(second.layers, [.safeAreas, .social9x16])
  }
}
