//
//  VideoEditorAutomaticCameraTests.swift
//  MatterTests
//
//  A project's automatic camera: zoom blocks around bursts of clicks and
//  typing, read from the pointer track a recorder leaves in the project; and
//  the export's ratio and resolution, chosen apart.
//

@testable import Matter
import XCTest

@MainActor
final class VideoEditorAutomaticCameraTests: XCTestCase {
  func testActionsCloseTogetherShareOneBlockAndPausesSplitThem() {
    let segments = VideoEditorState.automaticCameraSegments(
      actionTimes: [2, 2.4, 3.1, 4.5, 12, 12.2],
      duration: 20
    )
    XCTAssertEqual(segments.count, 2)
    XCTAssertEqual(segments[0].startTime, 1.5, accuracy: 0.001)
    XCTAssertEqual(segments[0].endTime, 5.5, accuracy: 0.001)
    XCTAssertEqual(segments[1].startTime, 11.5, accuracy: 0.001)
    XCTAssertEqual(segments[1].endTime, 13.2, accuracy: 0.001)
    XCTAssertTrue(segments.allSatisfy(\.isAutoMode))
  }

  func testALongBurstBecomesBlocksEndToEndWithinTheTimeline() {
    let times = stride(from: 1.0, through: 50.0, by: 1.0).map { $0 }
    let segments = VideoEditorState.automaticCameraSegments(actionTimes: times, duration: 50.5)
    XCTAssertEqual(segments.count, 2)
    XCTAssertEqual(segments[0].duration, ZoomSegment.maxDuration, accuracy: 0.001)
    XCTAssertEqual(segments[1].startTime, segments[0].endTime, accuracy: 0.001)
    XCTAssertLessThanOrEqual(segments[1].endTime, 50.5 + 0.001)
  }

  func testNoActionsNoBlocks() {
    XCTAssertTrue(VideoEditorState.automaticCameraSegments(actionTimes: [], duration: 30).isEmpty)
  }

  func testAProjectsCursorTrackBecomesMouseTrackingData() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorAutomaticCameraTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let json = #"{"version":1,"samplesPerSecond":60,"width":3840,"height":2160,"samples":[[0,0.62,0.78],[0.017,0.6,0.7],[0.033,0.5,0.5]]}"#
    try Data(json.utf8).write(to: directory.appendingPathComponent("cursor.json"))
    let manifest = VideoProjectManifest(video: "video.mp4")
    let project = VideoEditorProject(
      record: VideoProjectRecord(manifest: manifest, sourceBundlePath: "/tmp/x.matter", duration: 1, importedSounds: []),
      directoryURL: directory
    )
    let metadata = try XCTUnwrap(project.cursorMetadata())
    XCTAssertEqual(metadata.mouseSamples.count, 3)
    XCTAssertEqual(metadata.coordinateSpace, .topLeftNormalized)
    XCTAssertEqual(metadata.mouseSamples[2].normalizedX, 0.5, accuracy: 0.0001)
    XCTAssertEqual(metadata.captureSize, CGSize(width: 3840, height: 2160))
  }

  func testARatioKeepsItsShapeWhenTheSizeChanges() {
    var settings = ExportSettings()
    settings.dimensionPreset = .ratio1x1
    let natural = CGSize(width: 3840, height: 2160)
    XCTAssertEqual(settings.exportSize(from: natural), CGSize(width: 2160, height: 2160))
    settings.ratioShortSide = 1080
    XCTAssertEqual(settings.exportSize(from: natural), CGSize(width: 1080, height: 1080))
    settings.dimensionPreset = .ratio9x16
    XCTAssertEqual(settings.exportSize(from: natural), CGSize(width: 1080, height: 1920))
  }

  func testTheRatioResolutionSurvivesSavingARecipe() throws {
    var settings = ExportSettings()
    settings.dimensionPreset = .ratio16x9
    settings.ratioShortSide = 720
    let decoded = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(decoded.ratioShortSide, 720)
    XCTAssertEqual(decoded, settings)
  }
}
