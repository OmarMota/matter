//
//  VideoEditorClipStripInteractionTests.swift
//  MatterTests
//
//  Clicks on the timeline's clip strip: the scissors cut without a hover event
//  having armed them first, and the delete chip removes a piece.
//

import AppKit
import AVFoundation
@testable import Matter
import SwiftUI
import XCTest

@MainActor
final class VideoEditorClipStripInteractionTests: XCTestCase {
  private static let width: CGFloat = 400
  private static let height: CGFloat = 64

  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorClipStripInteractionTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Hit Test

  func testCutTime_mapsThePointerToTheTimelineAndSkipsEdgesAndHandles() async throws {
    let state = try await makeState()

    // Middle of a 4 s clip on a 400 pt strip.
    XCTAssertEqual(try XCTUnwrap(cutTime(at: 200)), 2.0, accuracy: 0.001)
    // The selected clip's trim handles reach 22 pt inward from each edge.
    XCTAssertNil(cutTime(at: 10))
    XCTAssertNil(cutTime(at: 390))
    XCTAssertEqual(try XCTUnwrap(cutTime(at: 40)), 0.4, accuracy: 0.001)

    // After a cut the second piece is selected: its handles now sit on the seam.
    XCTAssertTrue(state.split(atTimeline: 2))
    XCTAssertNil(cutTime(at: 205))
    XCTAssertEqual(try XCTUnwrap(cutTime(at: 100)), 1.0, accuracy: 0.001)

    // An unselected piece has no handles: a cut just inside its edge is fine, but
    // never closer than the minimum clip length.
    state.selectClip(id: nil)
    XCTAssertNotNil(cutTime(at: 188))
    XCTAssertNil(cutTime(at: 199))

    func cutTime(at x: CGFloat) -> TimeInterval? {
      VideoEditorClipStripView.cutTime(at: CGPoint(x: x, y: 40), timelineWidth: Self.width, state: state)
    }
  }

  func testCutTime_agreesWithSplitAcrossTheStrip() async throws {
    let state = try await makeState()
    state.selectClip(id: nil)

    for x in stride(from: CGFloat(0), through: Self.width, by: 7) {
      let time = TimeInterval(x / Self.width) * 4
      let hit = VideoEditorClipStripView.cutTime(at: CGPoint(x: x, y: 40), timelineWidth: Self.width, state: state)
      XCTAssertEqual(hit != nil, state.canSplit(atTimeline: time), "x=\(x)")
    }
  }

  func testDeleteChip_onlyOnceThereArePiecesAndWhereItFits() {
    let clip = TimelineClip(source: .primary, sourceDuration: 4)

    XCTAssertNil(VideoEditorClipStripView.deleteChipX(for: clip, width: 200, clipCount: 1))
    XCTAssertNotNil(VideoEditorClipStripView.deleteChipX(for: clip, width: 200, clipCount: 2))
    XCTAssertNil(VideoEditorClipStripView.deleteChipX(for: clip, width: 40, clipCount: 2))
  }

  // MARK: - Clicks

  func testClick_cutsWithoutAHoverEventAndAgainWithoutMoving() async throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    let state = try await makeState()
    let window = host(state)
    defer { window.close() }

    // No mouseMoved first: before the fix the scissors were armed only by hover,
    // so this click just moved the playhead.
    click(at: NSPoint(x: 200, y: 32), in: window)
    XCTAssertEqual(state.clips.count, 2)
    XCTAssertEqual(state.clips.map(\.duration), [2, 2])

    click(at: NSPoint(x: 100, y: 32), in: window)
    XCTAssertEqual(state.clips.count, 3)
    XCTAssertEqual(state.clips.map(\.duration)[0], 1, accuracy: 0.001)
  }

  func testClick_onTheDeleteChipRemovesThePiece() async throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 1))
    let selected = try XCTUnwrap(state.selectedClip)
    let window = host(state)
    defer { window.close() }

    // The second piece spans 1–4 s, i.e. 100–400 pt less the cosmetic gap.
    let block = try VideoEditorClipStripView.Geometry(timelineWidth: Self.width, timelineDuration: 4)
      .block(for: XCTUnwrap(state.placements.last))
    let chipX = try XCTUnwrap(VideoEditorClipStripView.deleteChipX(for: selected, width: block.width, clipCount: 2))
    let chipCentre = block.start + chipX + VideoEditorClipStripView.deleteChipSize / 2
    // Window coordinates run bottom-up; the chip sits at the top of the strip.
    click(at: NSPoint(x: chipCentre, y: Self.height - 12), in: window)

    XCTAssertEqual(state.clips.count, 1)
    XCTAssertEqual(state.sequenceDuration, 1, accuracy: 0.001)
  }

  // MARK: - Helpers

  private func makeState() async throws -> VideoEditorState {
    let url = try await VideoEditorTestVideo.make(in: directory, named: "clip-\(UUID().uuidString).mov", duration: 4)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    XCTAssertEqual(CMTimeGetSeconds(state.timelineDuration), 4, accuracy: 0.001)
    return state
  }

  private func host(_ state: VideoEditorState) -> NSWindow {
    let strip = VideoEditorClipStripView(
      state: state,
      thumbnailCache: state.clipThumbnailCache,
      timelineWidth: Self.width,
      trackHeight: Self.height
    )
    let hosting = NSHostingView(rootView: strip.frame(width: Self.width, height: Self.height))
    let window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: Self.width, height: Self.height),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.orderFrontRegardless()
    hosting.layoutSubtreeIfNeeded()
    spin()
    return window
  }

  private func click(at point: NSPoint, in window: NSWindow) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      guard let event = NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 1
      ) else {
        return XCTFail("Could not create \(type) event")
      }
      window.sendEvent(event)
      spin()
    }
  }

  private func spin() {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
  }
}

/// A few seconds of solid 64×64 frames at 10 fps, for tests that need a real asset.
enum VideoEditorTestVideo {
  static func make(in directory: URL, named name: String, duration: TimeInterval = 4) async throws -> URL {
    let url = directory.appendingPathComponent(name)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 64,
        AVVideoHeightKey: 64,
      ]
    )
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: 64,
        kCVPixelBufferHeightKey as String: 64,
      ]
    )
    writer.add(input)
    guard writer.startWriting() else {
      throw writer.error ?? NSError(domain: "VideoEditorTestVideo", code: 1)
    }
    writer.startSession(atSourceTime: .zero)

    let frameRate: Int32 = 10
    for index in 0 ..< Int(duration * Double(frameRate)) {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      var pixelBuffer: CVPixelBuffer?
      CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
      guard let pixelBuffer,
            adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(index), timescale: frameRate))
      else {
        throw writer.error ?? NSError(domain: "VideoEditorTestVideo", code: 2)
      }
    }

    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else {
      throw writer.error ?? NSError(domain: "VideoEditorTestVideo", code: 3)
    }
    return url
  }

  static func duration(of url: URL) async throws -> TimeInterval {
    try CMTimeGetSeconds(await AVURLAsset(url: url).load(.duration))
  }
}
