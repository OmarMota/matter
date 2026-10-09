//
//  VideoEditorSoundLibraryTests.swift
//  MatterTests
//
//  Round three: the Video Producer catalogue (favourites first, the Sound
//  Studio folder beside it, a drive that is not mounted), Replace for every
//  clip sharing a sound or only one (one undo step), Select All with This
//  Sound, volume for a multi-selection, and the Sounds master level reaching
//  the exported mix.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorSoundLibraryTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSoundLibraryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Catalogue

  func testCatalogueReadsDriveAndMatterSoundsFavouritesFirst() throws {
    let producer = directory.appendingPathComponent("Video_Producer", isDirectory: true)
    let library = producer.appendingPathComponent("studio/library", isDirectory: true)
    let drive = directory.appendingPathComponent("Drive", isDirectory: true)
    try FileManager.default.createDirectory(at: library.appendingPathComponent("sound/matter"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: drive.appendingPathComponent("SIGNAL/Beeps"), withIntermediateDirectories: true)
    let click = SoundDSP.wavData(VideoEditorProjectSoundsTests.click())
    try click.write(to: drive.appendingPathComponent("SIGNAL/Beeps/Beep_High_11.wav"))
    try click.write(to: drive.appendingPathComponent("Ding.wav"))
    try click.write(to: library.appendingPathComponent("sound/matter/capture-chime-1.wav"))
    let catalog: [String: Any] = [
      "root": drive.path,
      "items": [
        ["path": "Ding.wav", "dur": 0.08, "cat": "Varie", "pack": "Varie", "license": "sconosciuta", "name": "Ding"],
        ["path": "SIGNAL/Beeps/Beep_High_11.wav", "dur": 0.08, "cat": "Beeps", "pack": "MotionPulse",
         "license": "commerciale", "name": "Beep High 11"],
        ["path": "matter/capture-chime-1.wav", "dur": 0.08, "cat": "Matter", "pack": "Matter", "name": "Capture · Chime"],
      ],
    ]
    try JSONSerialization.data(withJSONObject: catalog).write(to: library.appendingPathComponent("catalog.json"))
    try JSONSerialization.data(withJSONObject: ["SIGNAL/Beeps/Beep_High_11.wav": ["note": "click UI", "at": "2026-10-09"]])
      .write(to: library.appendingPathComponent("favorites.json"))

    let studio = directory.appendingPathComponent("Sounds", isDirectory: true)
    try FileManager.default.createDirectory(at: studio, withIntermediateDirectories: true)
    try click.write(to: studio.appendingPathComponent("capture.wav"))

    let contents = VideoEditorSoundLibrary.load(
      projectDirectory: nil, projectSounds: [], soundStudioFolder: studio, bundledSounds: [],
      videoProducerRoot: producer
    )
    XCTAssertEqual(contents.items.first?.name, "Beep High 11", "Favourites first")
    XCTAssertTrue(contents.items.first?.isFavorite ?? false)
    XCTAssertTrue(contents.items.first?.detail.contains("click UI") ?? false)
    XCTAssertEqual(contents.items.first { $0.name == "Capture" }?.source, .soundStudio)
    XCTAssertEqual(
      contents.items.first { $0.name == "Capture · Chime" }?.url.standardizedFileURL,
      library.appendingPathComponent("sound/matter/capture-chime-1.wav").standardizedFileURL
    )
    XCTAssertEqual(contents.items.count, 4)
    XCTAssertEqual(contents.unavailableCount, 0)
    XCTAssertTrue(contents.items.first { $0.name == "Ding" }?.matches("varie") ?? false)

    // The drive unplugged: its sounds are counted, the ones beside the catalogue stay.
    try FileManager.default.removeItem(at: drive)
    let offline = VideoEditorSoundLibrary.catalogItems(videoProducerRoot: producer)
    XCTAssertEqual(offline.items.map(\.name), ["Capture · Chime"])
    XCTAssertEqual(offline.unavailableCount, 2)
  }

  // MARK: - Replace, select, volume

  func testReplaceSwapsEveryClipSharingTheSoundInOneUndo() async throws {
    let (state, project) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory, includeMusic: false)
    state.setSoundVolume(id: "s002", 0.5)
    state.setSoundVariant(id: "s002", SoundDSP.Variant.blip.rawValue)
    XCTAssertEqual(Set(state.soundsSharingSound(with: "s001").map(\.id)), ["s001", "s002"], "Both named Click, kind click")

    let candidate = directory.appendingPathComponent("Beep.wav")
    try SoundDSP.wavData(VideoEditorProjectSoundsTests.tone(seconds: 0.2)).write(to: candidate)
    XCTAssertEqual(try state.replaceSound(id: "s001", with: candidate, onlyThisClip: false, name: "Beep"), 2)

    let replaced = state.soundClips.filter { ["s001", "s002"].contains($0.id) }
    XCTAssertEqual(Set(replaced.map(\.file)).count, 1, "One copy of the new file")
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.fileURL(for: replaced[0]).path))
    let second = try XCTUnwrap(replaced.first { $0.id == "s002" })
    XCTAssertEqual(second.name, "Beep")
    XCTAssertEqual(second.duration, 0.2, accuracy: 0.01)
    XCTAssertEqual(second.start, 3, accuracy: 0.0001, "Start kept")
    XCTAssertEqual(second.volume, 0.5, accuracy: 0.0001, "Volume kept")
    XCTAssertEqual(second.effect?.variant, "blip", "Preset kept")

    state.undo()
    XCTAssertEqual(state.soundClips.filter { $0.name == "Click" }.count, 2, "One undo restores both")

    XCTAssertEqual(try state.replaceSound(id: "s002", with: candidate, onlyThisClip: true), 1)
    XCTAssertEqual(state.soundClips.first { $0.id == "s001" }?.name, "Click")
  }

  func testSelectAllWithThisSoundAndSetTheirVolumeTogether() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    state.selectAllSharingSound(with: "s001")
    XCTAssertEqual(Set(state.selectedSounds.map(\.id)), ["s001", "s002"])
    state.setSelectedSoundsVolume(0.25)
    state.setSelectedSoundsVolume(0.3)
    XCTAssertEqual(state.soundClips.filter { $0.id != "music" }.map(\.volume), [0.3, 0.3])
    XCTAssertEqual(state.musicSounds.first?.volume ?? 0, 0.3, accuracy: 0.0001, "Music untouched (imported at 0.3)")
    state.undo()
    XCTAssertEqual(state.soundClips.filter { $0.id != "music" }.map(\.volume), [1, 1], "A drag is one undo step")

    // ⇧-click toggles one out; ⌫ deletes what is selected.
    state.selectSound(id: "s002", extending: true)
    XCTAssertEqual(state.selectedSounds.map(\.id), ["s001"])
    XCTAssertTrue(state.perform(.deleteSelection))
    XCTAssertNil(state.soundClips.first { $0.id == "s001" })
    XCTAssertNotNil(state.soundClips.first { $0.id == "s002" })
  }

  func testSoundsLevelScalesEffectsNotMusicAndIsSaved() async throws {
    let (state, project) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    state.setSoundsLevel(0.5)
    let gains = state.soundGains
    XCTAssertEqual(gains["s002"]?.volume ?? 0, 0.5, accuracy: 0.0001)
    XCTAssertEqual(gains["music"]?.volume ?? 0, 0.3, accuracy: 0.0001)
    XCTAssertTrue(state.hasUnsavedChanges)

    let snapshot = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: project.videoURL)
    let encoded = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: snapshot))
    let decoded = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: encoded)
    XCTAssertEqual(decoded.sessionData(sourceSnapshotURL: project.videoURL, recordingMetadata: nil).soundsLevel, 0.5)

    state.undo()
    XCTAssertEqual(state.soundsLevel, VideoEditorLaneMix.defaultSoundsLevel, accuracy: 0.000_1, "Back to the lane's default, 10 dB down")
  }

  func testPlayheadTicksAreNotThinnedAtNormalSpeed() {
    // Ticks come every 1/30 s with a few ms of jitter: none may be dropped.
    XCTAssertLessThan(VideoEditorState.playheadMinimumTickInterval, 1.0 / 30.0 - 0.005)
  }
}
