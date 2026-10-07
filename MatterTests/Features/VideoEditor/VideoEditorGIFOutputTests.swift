//
//  VideoEditorGIFOutputTests.swift
//  MatterTests
//
//  GIF as an output of a video edit: the whole edit (cuts, crop) is rendered and made
//  into a GIF whose frame rate comes from Quality and whose size is capped; the temp
//  render is cleaned up; and GIF is refused, with a reason, past the length limit or
//  when the file has no picture.
//

import AVFoundation
import ImageIO
@testable import Matter
import UniformTypeIdentifiers
import XCTest

@MainActor
final class VideoEditorGIFOutputTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorGIFOutputTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Export

  func testExport_cutAndCroppedEditBecomesAGIF() async throws {
    let state = try await makeState(duration: 4, width: 320, height: 240)
    XCTAssertTrue(state.split(atTimeline: 2))
    state.removeClip(id: state.clips[0].id)
    XCTAssertEqual(state.sequenceDuration, 2, accuracy: 0.001)

    var settings = state.exportSettings
    settings.format = .gif
    settings.quality = .low // 10 fps
    settings.dimensionPreset = .crop
    settings.cropRect = CGRect(x: 40, y: 20, width: 200, height: 150)
    state.updateExportSettings(settings)
    XCTAssertNil(state.gifUnavailability)
    XCTAssertTrue(state.isMakingGIF)

    let output = directory.appendingPathComponent("edit.gif")
    let tempRendersBefore = gifTempDirectories()
    var progressValues: [Float] = []

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { progressValues.append($0) }

    let gif = try readGIF(output)
    XCTAssertEqual(gif.type, UTType.gif.identifier)
    XCTAssertEqual(gif.size, CGSize(width: 200, height: 150))
    // 2 s at 10 fps; the converter rounds the rendered length up to whole frames.
    XCTAssertTrue((19 ... 21).contains(gif.frameCount), "frames: \(gif.frameCount)")
    XCTAssertEqual(gif.frameDelay ?? 0, 0.1, accuracy: 0.001)

    XCTAssertEqual(progressValues.last, 1)
    XCTAssertTrue(progressValues.allSatisfy { (0 ... 1).contains($0) })
    XCTAssertEqual(gifTempDirectories(), tempRendersBefore, "The intermediate render is removed")
    XCTAssertEqual(Set(try visibleFiles()), Set(try sourceFiles() + ["edit.gif"]), "Only the GIF is written")
  }

  func testExport_qualityIsTheFrameRate() async throws {
    let state = try await makeState(duration: 1, width: 64, height: 64)
    var settings = state.exportSettings
    settings.format = .gif
    settings.quality = .high
    state.updateExportSettings(settings)
    let output = directory.appendingPathComponent("best.gif")

    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }

    let gif = try readGIF(output)
    XCTAssertEqual(gif.size, CGSize(width: 64, height: 64))
    XCTAssertTrue((19 ... 21).contains(gif.frameCount), "1 s at 20 fps, got \(gif.frameCount)")
    XCTAssertEqual(gif.frameDelay ?? 0, 0.05, accuracy: 0.001)
  }

  // MARK: - Mapping

  func testFrameRateFollowsQuality() {
    XCTAssertEqual(VideoEditorGIFOutput.framesPerSecond(for: .high), 20)
    XCTAssertEqual(VideoEditorGIFOutput.framesPerSecond(for: .medium), 15)
    XCTAssertEqual(VideoEditorGIFOutput.framesPerSecond(for: .low), 10)
  }

  func testPixelSizeCapsTheLongSideAndNeverUpscales() {
    XCTAssertEqual(VideoEditorGIFOutput.pixelSize(forVideoSize: CGSize(width: 1920, height: 1080)), CGSize(width: 960, height: 540))
    XCTAssertEqual(VideoEditorGIFOutput.pixelSize(forVideoSize: CGSize(width: 1080, height: 1920)), CGSize(width: 540, height: 960))
    XCTAssertEqual(VideoEditorGIFOutput.pixelSize(forVideoSize: CGSize(width: 3840, height: 2160)), CGSize(width: 960, height: 540))
    XCTAssertEqual(VideoEditorGIFOutput.pixelSize(forVideoSize: CGSize(width: 320, height: 240)), CGSize(width: 320, height: 240))

    let portrait = VideoEditorGIFOutput.converterOptions(quality: .medium, videoSize: CGSize(width: 1080, height: 1920))
    XCTAssertEqual(portrait.maxWidth, 540, "The converter caps width, so a tall video's cap is its scaled width")
    XCTAssertEqual(portrait.fps, 15)
  }

  func testIntermediateIsASilentBestQualityMP4WithTheSamePicture() {
    var settings = ExportSettings()
    settings.format = .gif
    settings.quality = .low
    settings.dimensionPreset = .crop
    settings.cropRect = CGRect(x: 10, y: 10, width: 100, height: 100)
    let intermediate = VideoEditorGIFOutput.intermediateSettings(from: settings)
    XCTAssertEqual(intermediate.format, .mp4H264)
    XCTAssertEqual(intermediate.quality, .high)
    XCTAssertEqual(intermediate.audioMode, .mute)
    XCTAssertEqual(intermediate.dimensionPreset, .crop)
    XCTAssertEqual(intermediate.cropRect, settings.cropRect)
  }

  func testGIFIsAlwaysASeparateGIFFile() {
    XCTAssertTrue(ExportFormat.gif.makesSeparateFile)
    XCTAssertTrue(ExportFormat.audioM4A.makesSeparateFile)
    XCTAssertFalse(ExportFormat.mp4H264.makesSeparateFile)
    XCTAssertEqual(ExportFormat.gif.fileExtension(sourceExtension: "mov"), "gif")
  }

  func testEstimateGrowsWithFramesAndPixels() {
    let balanced = VideoEditorGIFOutput.estimatedFileSize(
      videoSize: CGSize(width: 1920, height: 1080), duration: 22, quality: .medium
    )
    // 960 × 540 × 330 frames × 0.35 B ≈ 60 MB: big, as a 22 s GIF is.
    XCTAssertEqual(Double(balanced), 960 * 540 * 330 * 0.35, accuracy: 1)
    let small = VideoEditorGIFOutput.estimatedFileSize(
      videoSize: CGSize(width: 1920, height: 1080), duration: 22, quality: .low
    )
    XCTAssertLessThan(small, balanced)
  }

  // MARK: - Limit

  func testLimit_reasons() {
    XCTAssertNil(VideoEditorGIFOutput.unavailability(hasVideoTrack: true, outputDuration: 22))
    XCTAssertNil(VideoEditorGIFOutput.unavailability(hasVideoTrack: true, outputDuration: 30))
    XCTAssertNil(VideoEditorGIFOutput.unavailability(hasVideoTrack: true, outputDuration: 30.9), "Shown as 0:30")
    XCTAssertEqual(VideoEditorGIFOutput.unavailability(hasVideoTrack: true, outputDuration: 72), .tooLong(72))
    XCTAssertEqual(VideoEditorGIFOutput.unavailability(hasVideoTrack: false, outputDuration: 5), .noVideoTrack)
    XCTAssertEqual(VideoEditorGIFOutput.unavailability(hasVideoTrack: false, outputDuration: 72), .noVideoTrack)
  }

  func testLimit_messageSaysTheLimitAndTheLength() {
    let message = VideoEditorGIFOutput.Unavailability.tooLong(72).message
    XCTAssertTrue(message.contains("30"), message)
    XCTAssertTrue(message.contains("1:12"), message)
    XCTAssertEqual(VideoEditorGIFOutput.Unavailability.noVideoTrack.message, L10n.VideoEditor.gifNoVideoHint)
  }

  func testLimit_followsTheEditsOutputLength() async throws {
    let state = try await makeState(duration: 32, width: 16, height: 16)
    XCTAssertEqual(state.gifUnavailability, .tooLong(32))

    XCTAssertTrue(state.split(atTimeline: 4))
    state.removeClip(id: state.clips[0].id)
    XCTAssertEqual(state.sequenceDuration, 28, accuracy: 0.001)
    XCTAssertNil(state.gifUnavailability, "Cutting it down makes GIF available")
  }

  // MARK: - Helpers

  private struct GIFInfo {
    let type: String?
    let frameCount: Int
    let size: CGSize
    let frameDelay: Double?
  }

  private func readGIF(_ url: URL) throws -> GIFInfo {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
    let gifProperties = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    let delay = gifProperties?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
      ?? gifProperties?[kCGImagePropertyGIFDelayTime] as? Double
    return GIFInfo(
      type: CGImageSourceGetType(source) as String?,
      frameCount: CGImageSourceGetCount(source),
      size: CGSize(width: width, height: height),
      frameDelay: delay
    )
  }

  private func gifTempDirectories() -> Set<String> {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
    return Set(names.filter { $0.hasPrefix("VideoEditorGIF-") })
  }

  private func visibleFiles() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { !$0.hasPrefix(".") }
      .sorted()
  }

  private func sourceFiles() throws -> [String] {
    try visibleFiles().filter { $0.hasPrefix("clip-") }
  }

  private func makeState(duration: TimeInterval, width: Int, height: Int) async throws -> VideoEditorState {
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
    XCTAssertTrue(state.hasVideoTrack)
    return state
  }
}
