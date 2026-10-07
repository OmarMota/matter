//
//  VideoEditorSpaceAndCropTests.swift
//  MatterTests
//
//  Pieces keep their place on the timeline: trims leave space, a space can be
//  selected and removed (one or all), deleting a piece still closes up, and undo
//  covers all of it. The space reaches the file as black and silence of the same
//  length, and a Custom size crops the picture to the pixels asked for.
//

import AVFoundation
@testable import Matter
import SwiftUI
import XCTest

@MainActor
final class VideoEditorSpaceAndCropTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorSpaceAndCropTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Trims Leave Space

  func testTrimLeftEdge_keepsTheRightEdgeAndOpensSpaceBefore() async throws {
    let state = try await makeState()
    let id = state.clips[0].id

    state.updateClip(id: id, sourceStart: 1)

    let placement = try XCTUnwrap(state.placements.first)
    XCTAssertEqual(placement.start, 1, accuracy: 0.001)
    XCTAssertEqual(placement.end, 4, accuracy: 0.001)
    XCTAssertEqual(state.gaps, [TimelineSequence.Gap(start: 0, end: 1, nextIndex: 0)])
    XCTAssertEqual(CMTimeGetSeconds(state.timelineDuration), 4, accuracy: 0.001)

    // Pulling the edge back out closes the space again, never past the source start.
    state.updateClip(id: id, sourceStart: -3)
    XCTAssertEqual(state.clips[0].sourceStart, 0, accuracy: 0.001)
    XCTAssertFalse(state.hasGaps)
  }

  func testTrimRightEdge_leavesSpaceAfterAndStopsAtTheNextPiece() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    let first = state.clips[0].id

    state.updateClip(id: first, sourceEnd: 1.5)
    XCTAssertEqual(state.gaps.map(\.start), [1.5])
    XCTAssertEqual(state.placements[1].start, 2, accuracy: 0.001)

    // Growing it back stops at the next piece: pieces never overlap.
    state.updateClip(id: first, sourceEnd: 3.5)
    XCTAssertEqual(state.clips[0].sourceEnd, 2, accuracy: 0.001)
    XCTAssertFalse(state.hasGaps)
  }

  // MARK: - Removing Space

  func testRemoveSpace_movesEverythingAfterItLeftAndUndoRestoresIt() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3) // second piece now 3–4 at timeline 3
    XCTAssertEqual(state.gaps.map(\.duration), [1])

    state.selectGap(startingAt: 2)
    XCTAssertNotNil(state.selectedGap)
    XCTAssertNil(state.selectedClipId, "A space and a piece are never both selected")
    XCTAssertTrue(state.canDeleteSelection)

    state.deleteSelection()

    XCTAssertFalse(state.hasGaps)
    XCTAssertNil(state.selectedGapStart)
    XCTAssertEqual(state.placements[1].start, 2, accuracy: 0.001)
    XCTAssertEqual(state.sequenceDuration, 3, accuracy: 0.001)

    state.undo()
    XCTAssertEqual(state.gaps.map(\.duration), [1])
    XCTAssertEqual(state.sequenceDuration, 4, accuracy: 0.001)
    state.redo()
    XCTAssertFalse(state.hasGaps)
  }

  func testRemoveAllSpace_closesUpEveryPiece() async throws {
    let state = try await makeState(duration: 6)
    XCTAssertTrue(state.split(atTimeline: 2))
    XCTAssertTrue(state.split(atTimeline: 4))
    state.updateClip(id: state.clips[0].id, sourceStart: 0.5)
    state.updateClip(id: state.clips[2].id, sourceStart: 5)
    XCTAssertEqual(state.gaps.count, 2)

    state.removeAllGaps()

    XCTAssertFalse(state.hasGaps)
    XCTAssertEqual(state.placements.map(\.start), [0, 1.5, 3.5])
    XCTAssertEqual(state.sequenceDuration, 4.5, accuracy: 0.001)
    state.undo()
    XCTAssertEqual(state.gaps.count, 2)
  }

  func testDeletePiece_closesUpAndKeepsTheSpaceBeforeIt() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3)

    state.removeClip(id: state.clips[1].id)

    XCTAssertEqual(state.clips.count, 1)
    // The deleted piece's own length went; the space before it stayed.
    XCTAssertEqual(state.sequenceDuration, 2, accuracy: 0.001)
    XCTAssertFalse(state.hasGaps, "Space after the last piece is not part of the timeline")
    state.undo()
    XCTAssertEqual(state.clips.count, 2)
    XCTAssertEqual(state.gaps.map(\.duration), [1])
  }

  func testSplit_keepsBothHalvesInPlaceAfterASpace() async throws {
    let state = try await makeState()
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    XCTAssertTrue(state.split(atTimeline: 2.5))
    XCTAssertEqual(state.placements.map(\.start), [1, 2.5])
    XCTAssertEqual(state.placements[1].sourceTime(at: 2.5), 2.5, accuracy: 0.001)
    state.undo()
    XCTAssertEqual(state.clips.count, 1)
    XCTAssertEqual(state.placements[0].start, 1, accuracy: 0.001)
  }

  // MARK: - Session

  func testSpaceSurvivesTheSession() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3)
    var settings = state.exportSettings
    settings.dimensionPreset = .crop
    settings.cropRect = CGRect(x: 0, y: 0, width: 32, height: 32)
    state.updateExportSettings(settings)

    let snapshot = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: state.editingSourceURL)
    let persisted = PersistedVideoEditorEditState(sessionData: snapshot)
    let decoded = try JSONDecoder().decode(
      PersistedVideoEditorEditState.self,
      from: JSONEncoder().encode(persisted)
    )
    XCTAssertEqual(decoded.clips, state.clips)
    XCTAssertEqual(decoded.exportSettings.cropRect, CGRect(x: 0, y: 0, width: 32, height: 32))
  }

  // MARK: - Tools and Keys

  func testCutTool_gatesTheStripHitTest() async throws {
    let state = try await makeState()
    state.timelineTool = .select
    XCTAssertNil(VideoEditorClipStripView.cutTime(at: CGPoint(x: 200, y: 40), timelineWidth: 400, state: state))
    state.timelineTool = .cut
    XCTAssertEqual(
      try XCTUnwrap(VideoEditorClipStripView.cutTime(at: CGPoint(x: 200, y: 40), timelineWidth: 400, state: state)),
      2,
      accuracy: 0.001
    )
  }

  // MARK: - Export

  func testExport_rendersSpaceAsBlackOfTheSameLength() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3)
    XCTAssertEqual(state.sequenceDuration, 4, accuracy: 0.001)
    let output = directory.appendingPathComponent("space.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let rendered = try await VideoEditorTestVideo.duration(of: output)
    XCTAssertEqual(rendered, 4, accuracy: 0.15)
  }

  func testExport_leadingSpaceOnASingleTrimmedPieceUsesTheCompositionPath() async throws {
    let state = try await makeState()
    state.updateClip(id: state.clips[0].id, sourceStart: 1.5)
    XCTAssertEqual(state.clips.count, 1)
    XCTAssertTrue(state.hasSequenceEdits)
    let output = directory.appendingPathComponent("leading.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let rendered = try await VideoEditorTestVideo.duration(of: output)
    XCTAssertEqual(rendered, 4, accuracy: 0.15)
  }

  func testExport_customSizeCropsToEvenSourcePixels() async throws {
    let state = try await makeState(width: 320, height: 240)
    var settings = state.exportSettings
    settings.dimensionPreset = .crop
    settings.cropRect = CGRect(x: 40, y: 20, width: 201, height: 151)
    state.updateExportSettings(settings)
    XCTAssertEqual(state.exportSettings.exportSize(from: state.naturalSize), CGSize(width: 200, height: 150))
    let output = directory.appendingPathComponent("crop.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let size = try await VideoEditorTestVideo.pixelSize(of: output)
    XCTAssertEqual(size, CGSize(width: 200, height: 150))
    let rendered = try await VideoEditorTestVideo.duration(of: output)
    XCTAssertEqual(rendered, 4, accuracy: 0.15)
  }

  func testExport_cropWithBackgroundAndZoomFramesTheCrop() async throws {
    let state = try await makeState(width: 320, height: 240)
    var settings = state.exportSettings
    settings.dimensionPreset = .crop
    settings.cropRect = CGRect(x: 0, y: 0, width: 160, height: 160)
    state.updateExportSettings(settings)
    state.backgroundStyle = .solidColor(.black)
    state.backgroundPadding = 20
    state.addZoom(at: 2)
    let output = directory.appendingPathComponent("crop-framed.mov")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let size = try await VideoEditorTestVideo.pixelSize(of: output)
    XCTAssertEqual(size, CGSize(width: 200, height: 200))
  }

  func testExportSettings_resolutionPresetsScaleTheShortSide() {
    var settings = ExportSettings()
    settings.dimensionPreset = .p720
    XCTAssertEqual(settings.exportSize(from: CGSize(width: 2560, height: 1440)), CGSize(width: 1280, height: 720))
    settings.dimensionPreset = .p1080
    XCTAssertEqual(settings.exportSize(from: CGSize(width: 1080, height: 1920)), CGSize(width: 1080, height: 1920))
    settings.dimensionPreset = .p2160
    XCTAssertEqual(settings.exportSize(from: CGSize(width: 1920, height: 1080)), CGSize(width: 3840, height: 2160))
  }

  func testCropLayout_largestCropOfARatioStaysCentredAndInside() {
    let natural = CGSize(width: 2560, height: 1440)
    let square = VideoEditorExportLayout.largestCrop(
      aspect: 1,
      centredOn: CGRect(origin: .zero, size: natural),
      in: natural
    )
    XCTAssertEqual(square, CGRect(x: 560, y: 0, width: 1440, height: 1440))

    let portrait = VideoEditorExportLayout.largestCrop(
      aspect: 9.0 / 16.0,
      centredOn: CGRect(x: 2000, y: 0, width: 500, height: 500),
      in: natural
    )
    XCTAssertEqual(portrait.maxX, 2560, accuracy: 0.5, "Pushed back inside the frame")
    XCTAssertEqual(portrait.height, 1440, accuracy: 0.5)

    let clamped = VideoEditorExportLayout.clampedCrop(CGRect(x: -10, y: 1400, width: 10, height: 10), in: natural)
    XCTAssertEqual(clamped, CGRect(x: 0, y: 1376, width: 64, height: 64))
  }

  // MARK: - Helpers

  private func makeState(duration: TimeInterval = 4, width: Int = 64, height: Int = 64) async throws -> VideoEditorState {
    let url = try await VideoEditorTestVideo.make(
      in: directory,
      named: "clip-\(UUID().uuidString).mov",
      duration: duration,
      width: width,
      height: height
    )
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    XCTAssertEqual(CMTimeGetSeconds(state.duration), duration, accuracy: 0.001)
    return state
  }
}
