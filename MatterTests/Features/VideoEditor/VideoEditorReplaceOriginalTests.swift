//
//  VideoEditorReplaceOriginalTests.swift
//  MatterTests
//
//  Replace writes the render over the capture's own file, and export formats resolve
//  to the right container.
//

import AVFoundation
@testable import Matter
import XCTest

final class VideoEditorReplaceOriginalTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorReplaceOriginalTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testSameFormatReplacesOriginalInPlace() throws {
    let original = try write("original", to: "clip.mov")
    let rendered = try writeRender("edited", extension: "mov")

    let result = try VideoEditorExporter.commitReplacement(renderedURL: rendered, over: original)

    XCTAssertEqual(result.standardizedFileURL.path, original.standardizedFileURL.path)
    XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "edited")
    XCTAssertFalse(FileManager.default.fileExists(atPath: rendered.path))
    XCTAssertEqual(try visibleFiles(), ["clip.mov"])
  }

  func testFormatChangeKeepsNameAndRemovesOldFile() throws {
    let original = try write("original", to: "clip.mov")
    let rendered = try writeRender("edited", extension: "mp4")

    let result = try VideoEditorExporter.commitReplacement(renderedURL: rendered, over: original)

    XCTAssertEqual(result.lastPathComponent, "clip.mp4")
    XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "edited")
    XCTAssertEqual(try visibleFiles(), ["clip.mp4"])
  }

  func testFormatChangeNeverOverwritesAnUnrelatedFile() throws {
    let original = try write("original", to: "clip.mov")
    let unrelated = try write("someone else", to: "clip.mp4")
    let rendered = try writeRender("edited", extension: "mp4")

    let result = try VideoEditorExporter.commitReplacement(renderedURL: rendered, over: original)

    XCTAssertEqual(result.lastPathComponent, "clip 2.mp4")
    XCTAssertEqual(try String(contentsOf: unrelated, encoding: .utf8), "someone else")
    XCTAssertEqual(try visibleFiles(), ["clip 2.mp4", "clip.mp4"])
  }

  func testExportFormatsResolveContainer() {
    XCTAssertEqual(ExportFormat.original.fileExtension(sourceExtension: "MOV"), "mov")
    XCTAssertEqual(ExportFormat.original.fileType(sourceExtension: "mov"), .mov)
    XCTAssertEqual(ExportFormat.mp4H264.fileType(sourceExtension: "mov"), .mp4)
    XCTAssertEqual(ExportFormat.mp4HEVC.exportPreset(quality: .low), AVAssetExportPresetHEVCHighestQuality)
    XCTAssertEqual(ExportFormat.movH264.fileExtension(sourceExtension: "mp4"), "mov")
    XCTAssertEqual(ExportFormat.audioM4A.fileType(sourceExtension: "mov"), .m4a)
    XCTAssertEqual(ExportFormat.audioM4A.exportPreset(quality: .high), AVAssetExportPresetAppleM4A)
    XCTAssertTrue(ExportFormat.audioM4A.isAudioOnly)
  }

  func testRecipesSavedBeforeFormatsStillDecode() throws {
    let legacy = #"{"quality":"Low","dimensionPreset":"50%","customWidth":1920,"customHeight":1080,"#
      + #""aspectRatioLocked":true,"audioMode":"Mute","audioVolume":0,"systemAudioVolume":0,"#
      + #""microphoneAudioVolume":0}"#
    let settings = try JSONDecoder().decode(ExportSettings.self, from: Data(legacy.utf8))

    XCTAssertEqual(settings.format, .original)
    XCTAssertEqual(settings.quality, .low)
    XCTAssertEqual(settings.dimensionPreset, .percent50)
    XCTAssertEqual(settings.audioMode, .mute)

    var converted = settings
    converted.format = .mp4HEVC
    let roundTrip = try JSONDecoder().decode(ExportSettings.self, from: JSONEncoder().encode(converted))
    XCTAssertEqual(roundTrip, converted)
  }

  // MARK: - Helpers

  private func write(_ contents: String, to name: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  /// Renders land in the system temp directory, outside the destination folder.
  private func writeRender(_ contents: String, extension ext: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(ext)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func visibleFiles() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { !$0.hasPrefix(".") }
      .sorted()
  }
}
