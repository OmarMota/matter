//
//  VideoEditorSoundTimelineEditingTests.swift
//  MatterTests
//
//  The Sounds lane as an editing surface: a selection moves together keeping
//  its spacing, ⌥-drag and ⌘D duplicate, ⌘C / ⌘V copy and paste at the
//  playhead, the arrows nudge the selection a frame, ⇧-click takes a range.
//  Each edit is one undo step.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorSoundTimelineEditingTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSoundTimelineEditingTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func start(_ state: VideoEditorState, _ id: String) throws -> TimeInterval {
    let clip = try XCTUnwrap(state.soundClips.first { $0.id == id })
    return try XCTUnwrap(state.soundSequenceRange(for: clip)).lowerBound
  }

  func testKeysMapToTheSoundCommands() {
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 8, characters: "c", modifiers: .command), .copySounds)
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 9, characters: "v", modifiers: .command), .pasteSounds)
    XCTAssertEqual(VideoEditorWindow.keyCommand(keyCode: 2, characters: "d", modifiers: .command), .duplicateSounds)
  }

  func testSelectionMovesTogetherKeepingItsSpacingInOneUndo() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let a0 = try start(state, "s001"), b0 = try start(state, "s002")
    state.selectAllSoundEffects()

    XCTAssertTrue(state.moveSounds(ids: ["s001", "s002"], by: 0.25))
    XCTAssertEqual(try start(state, "s001"), a0 + 0.25, accuracy: 0.002)
    XCTAssertEqual(try start(state, "s002"), b0 + 0.25, accuracy: 0.002)

    // Pushed past the start, the whole selection stops at 0 and keeps its spacing.
    XCTAssertTrue(state.moveSounds(ids: ["s001", "s002"], by: -100))
    XCTAssertEqual(try start(state, "s001"), 0, accuracy: 0.002)
    XCTAssertEqual(try start(state, "s002") - start(state, "s001"), b0 - a0, accuracy: 0.002)

    state.undo()
    state.undo()
    XCTAssertEqual(try start(state, "s001"), a0, accuracy: 0.002)
    XCTAssertEqual(try start(state, "s002"), b0, accuracy: 0.002)
  }

  func testDuplicateDropsCopiesAfterTheSelectionAndSelectsThem() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let count = state.soundClips.count
    let b0 = try start(state, "s002")
    state.selectSound(id: "s002")

    XCTAssertTrue(state.perform(.duplicateSounds))
    XCTAssertEqual(state.soundClips.count, count + 1)
    let copy = try XCTUnwrap(state.selectedSounds.first)
    XCTAssertNotEqual(copy.id, "s002")
    XCTAssertEqual(copy.file, state.soundClips.first { $0.id == "s002" }?.file, "A copy plays the same file")
    XCTAssertGreaterThan(try start(state, copy.id), b0)

    // ⌥-drag: copies shifted by the drag, the originals stay.
    XCTAssertTrue(state.duplicateSounds(ids: ["s002"], by: -1))
    XCTAssertEqual(state.soundClips.count, count + 2)
    XCTAssertEqual(try start(state, "s002"), b0, accuracy: 0.002)
    XCTAssertEqual(try start(state, try XCTUnwrap(state.selectedSoundId)), b0 - 1, accuracy: 0.002)

    state.undo()
    XCTAssertEqual(state.soundClips.count, count + 1)
  }

  func testCopyAndPasteAtThePlayhead() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let a0 = try start(state, "s001"), b0 = try start(state, "s002")
    state.selectAllSoundEffects()
    XCTAssertTrue(state.perform(.copySounds))

    state.clearSoundSelection()
    XCTAssertFalse(state.perform(.copySounds), "Nothing selected: ⌘C passes on")

    XCTAssertTrue(state.pasteSounds(atSequence: 0.2))
    let pasted = state.selectedSounds
    XCTAssertEqual(pasted.count, 2)
    let starts = try pasted.map { try start(state, $0.id) }.sorted()
    XCTAssertEqual(starts[0], 0.2, accuracy: 0.002)
    XCTAssertEqual(starts[1] - starts[0], b0 - a0, accuracy: 0.002, "Spacing kept")
  }

  func testArrowsNudgeTheSelectionAFrameElseTheyMoveThePlayhead() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    let b0 = try start(state, "s002")
    let frame = 1 / max(1, state.frameRate)
    state.selectSound(id: "s002")

    XCTAssertTrue(state.perform(.step(frames: 1)))
    XCTAssertEqual(try start(state, "s002"), b0 + frame, accuracy: 0.002)
    XCTAssertTrue(state.perform(.jump(seconds: -5)))
    XCTAssertEqual(try start(state, "s002"), b0 - 9 * frame, accuracy: 0.002, "⇧← is ten frames with a selection")

    state.clearSoundSelection()
    XCTAssertTrue(state.perform(.step(frames: 1)))
    XCTAssertEqual(try start(state, "s002"), b0 - 9 * frame, accuracy: 0.002, "No selection: the sound stays")
  }

  func testShiftClickSelectsTheRangeOnTheSameLane() async throws {
    let (state, _) = try await VideoEditorProjectSoundsTests.makeProjectState(in: directory)
    // A third click between the two.
    let mid = (try start(state, "s001") + start(state, "s002")) / 2
    state.selectSound(id: "s001")
    XCTAssertTrue(state.copySelectedSounds())
    XCTAssertTrue(state.pasteSounds(atSequence: mid))
    let middle = try XCTUnwrap(state.selectedSoundId)

    state.selectSound(id: "s001")
    state.selectSoundRange(to: "s002")
    XCTAssertEqual(Set(state.selectedSounds.map(\.id)), ["s001", middle, "s002"])
    XCTAssertFalse(state.selectedSounds.contains { $0.isMusic }, "The music lane is not in the range")
  }
}
