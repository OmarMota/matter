//
//  VideoEditorSoundLaneUXTests.swift
//  MatterTests
//
//  Round four: ⌘A / Esc / marquee selection and the toolbar's Delete act on
//  sounds; the lane headers' level and mute (and the -10 dB default, with
//  older recipes migrated) reach the preview's own audio mix; the library
//  lists each distinct sound once with its job and usage; the timeline's rows
//  squeeze to their minimums before it scrolls.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorSoundLaneUXTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSoundLaneUXTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Selection

  func testCommandAEscapeMarqueeAndToolbarDelete() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 0, characters: "a", modifiers: .command), .selectAll)
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 53, characters: nil, modifiers: []), .deselect)

    XCTAssertTrue(state.perform(.selectAll))
    XCTAssertEqual(Set(state.selectedSounds.map(\.id)), ["s001", "s002"], "Every sound effect, not the music")
    XCTAssertTrue(state.perform(.deselect))
    XCTAssertFalse(state.hasSoundSelection)
    XCTAssertFalse(state.perform(.deselect), "Esc with nothing selected passes through")

    // A marquee over 2.5…3.5 s catches only the click at 3 s; ⇧ adds the other.
    state.selectSounds(inSequence: 2.5 ... 3.5, music: false, extending: false)
    XCTAssertEqual(state.selectedSounds.map(\.id), ["s002"])
    state.selectSounds(inSequence: 0.4 ... 0.6, music: false, extending: true)
    XCTAssertEqual(Set(state.selectedSounds.map(\.id)), ["s001", "s002"])

    // The toolbar's trash (deleteSelection) deletes the sounds, in one undo.
    XCTAssertTrue(state.canDeleteSelection)
    state.deleteSelection()
    XCTAssertTrue(state.effectSounds.isEmpty)
    XCTAssertTrue(state.canUndo)
    state.undo()
    XCTAssertEqual(state.effectSounds.count, 2)
  }

  // MARK: - Lane level

  func testLaneHeadersScaleTheirLanesInThePreviewMix() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, includeMusic: false)
    state.updateSound(id: "s001") { $0.isMuted = true }
    XCTAssertEqual(state.laneMix.soundsLevel, VideoEditorLaneMix.defaultSoundsLevel, accuracy: 0.000_1)

    func clickPeak() async throws -> Float {
      let item = try await state.makePreviewItemForMeasurement()
      let samples = try await VideoEditorPreviewSyncProbeTests.mixedAudio(of: item, rate: 8_000)
      return samples[min(samples.count, Int(2.95 * 8_000)) ..< min(samples.count, Int(3.2 * 8_000))].map(abs).max() ?? 0
    }
    let atDefault = try await clickPeak()
    state.setLaneMix { $0.soundsLevel = 1 }
    let atZero = try await clickPeak()
    XCTAssertEqual(Double(atDefault / atZero), VideoEditorLaneMix.defaultSoundsLevel, accuracy: 0.02, "-10 dB, as heard")

    state.setLaneMix { $0.soundsMuted = true }
    let muted = try await clickPeak()
    XCTAssertLessThan(muted, 0.001)
    state.undo()
    XCTAssertFalse(state.laneMix.soundsMuted)
  }

  func testOlderRecipesGetTheQuieterDefaultUnlessTheyMovedTheLevel() throws {
    let source = directory.appendingPathComponent("v.mov")
    var data = VideoEditorSessionData(sourceSnapshotURL: source, clips: [
      TimelineClip(source: .primary, sourceDuration: 4, timelineStart: 0),
    ])
    func roundTrip(soundsLevel: Double?) throws -> VideoEditorLaneMix {
      let encoded = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: data))
      var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
      object.removeValue(forKey: "laneMix")
      object["soundsLevel"] = soundsLevel
      let decoded = try JSONDecoder().decode(
        PersistedVideoEditorEditState.self,
        from: JSONSerialization.data(withJSONObject: object)
      )
      return decoded.sessionData(sourceSnapshotURL: source, recordingMetadata: nil).laneMix
    }
    XCTAssertEqual(try roundTrip(soundsLevel: 1), .default, "Round 3 wrote 1 for untouched lanes")
    XCTAssertEqual(try roundTrip(soundsLevel: nil), .default)
    XCTAssertEqual(try roundTrip(soundsLevel: 0.5).soundsLevel, 0.5, "A moved level is kept")

    data.laneMix.musicMuted = true
    let encoded = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: data))
    let decoded = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: encoded)
    XCTAssertTrue(decoded.sessionData(sourceSnapshotURL: source, recordingMetadata: nil).laneMix.musicMuted)
  }

  func testDecibelSlidersMapBothWays() {
    XCTAssertEqual(VideoEditorDecibels.decibels(fromLinear: 1), 0, accuracy: 0.000_1)
    XCTAssertEqual(VideoEditorDecibels.decibels(fromLinear: 0), VideoEditorDecibels.floor)
    XCTAssertEqual(VideoEditorDecibels.linear(fromDecibels: -6), 0.501, accuracy: 0.001)
    XCTAssertEqual(VideoEditorDecibels.linear(fromDecibels: VideoEditorDecibels.floor), 0, "The bottom is silence")
    XCTAssertEqual(VideoEditorLaneHeaderLabel.full(-10), "−10.0 dB")
  }

  // MARK: - Library

  func testLibraryListsEachDistinctSoundOnceWithItsJobAndUsage() async throws {
    let (state, project) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let studio = directory.appendingPathComponent("Sounds", isDirectory: true)
    try FileManager.default.createDirectory(at: studio, withIntermediateDirectories: true)
    let wav = SoundDSP.wavData(VideoEditorProjectSoundsTests.click())
    try wav.write(to: studio.appendingPathComponent("copy.wav"))
    let bundledCopy = directory.appendingPathComponent("Matter-copy.wav")
    let bundledDelete = directory.appendingPathComponent("Matter-delete.wav")
    try wav.write(to: bundledCopy)
    try wav.write(to: bundledDelete)

    let contents = VideoEditorSoundLibrary.load(
      projectDirectory: project.directoryURL,
      projectSounds: state.soundClips,
      soundStudioFolder: studio,
      bundledSounds: [(.copy, bundledCopy), (.delete, bundledDelete)],
      videoProducerRoot: nil
    )
    let clicks = contents.items.filter { $0.name == "Click" }
    XCTAssertEqual(clicks.count, 1, "Two Click clips (two files) are one sound")
    XCTAssertEqual(clicks.first?.usageCount, 2)
    XCTAssertEqual(clicks.first?.category, "Click")
    XCTAssertEqual(contents.items.filter { $0.category == "Copy" }.count, 1, "Yours replaces the built-in Copy")
    XCTAssertEqual(contents.items.first { $0.category == "Copy" }?.url.lastPathComponent, "copy.wav")
    XCTAssertEqual(contents.items.first { $0.category == "Delete" }?.name, "Deleted")
    XCTAssertFalse(contents.items.contains { $0.category == "Music" }, "The music bed is not a sound effect")
    XCTAssertEqual(VideoEditorSoundLibrary.job(forKind: "tap"), "Click")
    XCTAssertEqual(VideoEditorSoundLibrary.job(forCatalogUse: "interfaccia", category: "Beeps"), "Click")
  }

  // MARK: - Layout

  func testTimelineRowsSqueezeToTheirMinimumsThenStop() {
    let rows = [
      VideoTimelineView.RowSize(natural: 96, minimum: 40),
      VideoTimelineView.RowSize(natural: 26, minimum: 26),
      VideoTimelineView.RowSize(natural: 30, minimum: 22),
    ]
    XCTAssertEqual(VideoTimelineView.fit(rows, into: nil), [96, 26, 30])
    XCTAssertEqual(VideoTimelineView.fit(rows, into: 500), [96, 26, 30], "Room to spare: natural sizes")
    let half = VideoTimelineView.fit(rows, into: 120)
    XCTAssertEqual(half.reduce(0, +), 120, accuracy: 0.001)
    XCTAssertEqual(half[1], 26, "Fixed rows stay fixed")
    XCTAssertEqual(VideoTimelineView.fit(rows, into: 50), [40, 26, 22], "Never below the minimums: it scrolls")
    XCTAssertEqual(
      VideoEditorMainView.clampedTimelineHeight(5_000, in: 800),
      800 - VideoEditorMainView.minimumPreviewHeight
    )
    XCTAssertEqual(VideoEditorMainView.clampedTimelineHeight(10, in: 800), VideoEditorMainView.minimumTimelineHeight)
  }
}
