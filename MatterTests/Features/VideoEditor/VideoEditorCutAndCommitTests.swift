//
//  VideoEditorCutAndCommitTests.swift
//  MatterTests
//
//  A cut made on the timeline reaches the file: split and delete, delete before or
//  after the playhead, the in/out keys after a cut, the lengths the editor shows,
//  the rendered duration of Save as Copy and Replace, and a reopened session.
//

import AVFoundation
@testable import Matter
import XCTest

@MainActor
final class VideoEditorCutAndCommitTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorCutAndCommitTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Split and Delete

  func testSplitThenDelete_shortensTheSequence() async throws {
    let state = try await makeState()

    XCTAssertFalse(state.canSplit(atTimeline: 0.05))
    XCTAssertTrue(state.canSplit(atTimeline: 1.5))
    XCTAssertTrue(state.split(atTimeline: 1.5))
    XCTAssertEqual(state.clips.map(\.duration), [1.5, 2.5])
    // A cut only splits; nothing is removed until a piece is deleted.
    XCTAssertEqual(state.sequenceDuration, 4, accuracy: 0.001)

    state.removeClip(id: state.clips[0].id)

    XCTAssertEqual(state.sequenceDuration, 2.5, accuracy: 0.001)
    XCTAssertEqual(CMTimeGetSeconds(state.timelineDuration), 2.5, accuracy: 0.001)
    XCTAssertEqual(state.formattedTimelineDuration, "00:02")
  }

  func testTrimmedDurationBadge_countsAPieceCutFromTheMiddle() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 1))
    XCTAssertTrue(state.split(atTimeline: 3))
    state.removeClip(id: state.clips[1].id)

    // The primary in/out span is still 0–4 s; the badge must show the 2 s that play.
    XCTAssertEqual(CMTimeGetSeconds(state.trimmedDuration), 4, accuracy: 0.001)
    XCTAssertEqual(state.formattedTrimmedDuration, "00:02")
  }

  func testDeleteBeforeAndAfterPlayhead_removeTheSlotInOneUndoStep() async throws {
    let state = try await makeState()
    state.seek(to: CMTime(seconds: 1, preferredTimescale: 600))
    XCTAssertTrue(state.canDeleteBeforePlayhead)

    state.deleteBeforePlayhead()

    XCTAssertEqual(state.clips.count, 1)
    XCTAssertEqual(state.clips[0].sourceStart, 1, accuracy: 0.001)
    // Gone from the timeline, not left behind as a dimmed slot.
    XCTAssertEqual(CMTimeGetSeconds(state.timelineDuration), 3, accuracy: 0.001)
    XCTAssertEqual(CMTimeGetSeconds(state.currentTime), 0, accuracy: 0.01)

    state.seek(to: CMTime(seconds: 2, preferredTimescale: 600))
    state.deleteAfterPlayhead()
    XCTAssertEqual(state.sequenceDuration, 2, accuracy: 0.001)
    XCTAssertEqual(state.clips[0].sourceEnd, 3, accuracy: 0.001)

    state.undo()
    XCTAssertEqual(state.sequenceDuration, 3, accuracy: 0.001)
    state.undo()
    XCTAssertEqual(state.sequenceDuration, 4, accuracy: 0.001)
    state.redo()
    XCTAssertEqual(state.sequenceDuration, 3, accuracy: 0.001)
  }

  func testDeleteBeforePlayhead_dropsEarlierPieces() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 1))
    state.seek(to: CMTime(seconds: 2, preferredTimescale: 600))

    state.deleteBeforePlayhead()

    XCTAssertEqual(state.clips.count, 1)
    XCTAssertEqual(state.clips[0].sourceStart, 2, accuracy: 0.001)
    XCTAssertEqual(state.sequenceDuration, 2, accuracy: 0.001)
  }

  func testInAndOutKeys_followTheClipUnderThePlayheadAfterACut() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 1))
    state.removeClip(id: state.clips[0].id)
    // Timeline 0.5 s is now source 1.5 s. Read as source time it was clamped away.
    state.setTrimStart(CMTime(seconds: 0.5, preferredTimescale: 600))

    XCTAssertEqual(state.clips[0].sourceStart, 1.5, accuracy: 0.001)
    // The piece keeps its right edge: the half second it gave up is space before it.
    XCTAssertEqual(state.clips[0].duration, 2.5, accuracy: 0.001)
    XCTAssertEqual(state.sequenceDuration, 3, accuracy: 0.001)
    XCTAssertEqual(state.gaps.map(\.duration), [0.5])
  }

  // MARK: - Rendered Length

  func testSaveAsCopy_rendersTheCutSequence() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 1.5))
    state.removeClip(id: state.clips[0].id)
    let output = directory.appendingPathComponent("copy.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let copyDuration = try await VideoEditorTestVideo.duration(of: output)
    XCTAssertEqual(copyDuration, 2.5, accuracy: 0.15)
  }

  func testSaveAsCopy_singleTrimmedClipHonoursTheTrim() async throws {
    let state = try await makeState()
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    // The trim left a second of space before the piece; removing it closes up.
    XCTAssertTrue(state.hasSequenceEdits)
    state.removeAllGaps()
    XCTAssertFalse(state.hasSequenceEdits)
    let output = directory.appendingPathComponent("trimmed.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let copyDuration = try await VideoEditorTestVideo.duration(of: output)
    XCTAssertEqual(copyDuration, 3, accuracy: 0.15)
  }

  // MARK: - Replace and Reopen

  func testReplaceThenReopen_restoresTheRecipeOnTheSourceSnapshot() async throws {
    let store = VideoEditorSessionStore(rootDirectory: directory.appendingPathComponent("Sessions"))
    let url = try await VideoEditorTestVideo.make(in: directory, named: "capture.mov", duration: 4)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    XCTAssertTrue(state.split(atTimeline: 1))
    state.removeClip(id: state.clips[0].id)

    // What the window controller does on Replace: keep the unrendered source, render
    // over the file, then persist the recipe against the snapshot.
    let prepared = try await store.prepareSourceSnapshot(from: state.editingSourceURL, for: state.originalURL)
    let finalURL = try await VideoEditorExporter.replaceOriginal(state: state) { _ in }
    XCTAssertEqual(finalURL.standardizedFileURL.path, url.standardizedFileURL.path)
    let replacedDuration = try await VideoEditorTestVideo.duration(of: url)
    XCTAssertEqual(replacedDuration, 3, accuracy: 0.15)
    let snapshot = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: prepared.sourceURL)
    XCTAssertTrue(store.persist(snapshot, for: finalURL, preparedSourceDirectory: prepared.directoryURL))

    // Reopen: the original 4 s source with the cut applied, not the 3 s render.
    let sessionData = try XCTUnwrap(store.load(for: url))
    let reopened = VideoEditorState(url: url, sessionData: sessionData)
    await reopened.loadMetadata()
    XCTAssertEqual(CMTimeGetSeconds(reopened.duration), 4, accuracy: 0.001)
    XCTAssertEqual(reopened.clips, state.clips)
    XCTAssertEqual(reopened.sequenceDuration, 3, accuracy: 0.001)

    // A further cut works and re-renders from the snapshot without stacking edits.
    XCTAssertTrue(reopened.split(atTimeline: 2))
    reopened.removeClip(id: reopened.clips[1].id)
    XCTAssertEqual(reopened.sequenceDuration, 2, accuracy: 0.001)
    try await VideoEditorExporter.replaceOriginal(state: reopened) { _ in }
    let secondReplaceDuration = try await VideoEditorTestVideo.duration(of: url)
    XCTAssertEqual(secondReplaceDuration, 2, accuracy: 0.15)
  }

  // MARK: - Helpers

  private func makeState() async throws -> VideoEditorState {
    let url = try await VideoEditorTestVideo.make(in: directory, named: "clip-\(UUID().uuidString).mov", duration: 4)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    XCTAssertEqual(CMTimeGetSeconds(state.duration), 4, accuracy: 0.001)
    return state
  }
}
