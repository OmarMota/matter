//
//  VideoEditorClipStripInteractionTests.swift
//  MatterTests
//
//  Clicks and keys on the timeline's clip strip: the Cut tool cuts without a hover
//  event having armed it first, the Select tool only selects, and the editor's
//  single keys map to their commands.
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

  func testCutTime_onlyUnderTheCutToolAndNeverAtAnEdge() async throws {
    let state = try await makeState()

    // Select is the default tool: a click selects and seeks, it never cuts.
    XCTAssertEqual(state.timelineTool, .select)
    XCTAssertNil(cutTime(at: 200))

    state.timelineTool = .cut
    // Middle of a 4 s clip on a 400 pt strip.
    XCTAssertEqual(try XCTUnwrap(cutTime(at: 200)), 2.0, accuracy: 0.001)
    // The Cut tool has no trim handles, so it cuts right up to the minimum length.
    XCTAssertEqual(try XCTUnwrap(cutTime(at: 10)), 0.1, accuracy: 0.001)
    XCTAssertNil(cutTime(at: 5))
    XCTAssertNil(cutTime(at: 397))

    // Over a space there is nothing to cut.
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3)
    XCTAssertNil(cutTime(at: 250))
    XCTAssertNotNil(cutTime(at: 350))

    func cutTime(at x: CGFloat) -> TimeInterval? {
      VideoEditorClipStripView.cutTime(at: CGPoint(x: x, y: 40), timelineWidth: Self.width, state: state)
    }
  }

  func testCutTime_agreesWithSplitAcrossTheStrip() async throws {
    let state = try await makeState()
    state.timelineTool = .cut
    state.selectClip(id: nil)

    for x in stride(from: CGFloat(0), through: Self.width, by: 7) {
      let time = TimeInterval(x / Self.width) * 4
      let hit = VideoEditorClipStripView.cutTime(at: CGPoint(x: x, y: 40), timelineWidth: Self.width, state: state)
      XCTAssertEqual(hit != nil, state.canSplit(atTimeline: time), "x=\(x)")
    }
  }

  // MARK: - Keys

  func testEditorKeys_mapToTheirCommands() {
    func command(_ keyCode: UInt16, _ characters: String?, _ modifiers: NSEvent.ModifierFlags = []) -> VideoEditorKeyCommand? {
      VideoEditorWindow.keyCommand(keyCode: keyCode, characters: characters, modifiers: modifiers)
    }
    XCTAssertEqual(command(9, "v"), .selectTool)
    XCTAssertEqual(command(8, "c"), .cutTool)
    XCTAssertEqual(command(1, "s"), .cutAtPlayhead)
    XCTAssertEqual(command(51, nil), .deleteSelection)
    XCTAssertEqual(command(123, nil), .step(frames: -1))
    XCTAssertEqual(command(124, nil, .shift), .jump(seconds: 5))
    // ⌘C is the sounds' copy; with no sound selected the editor passes it on,
    // so it stays the system copy (see VideoEditorSoundTimelineEditingTests).
    XCTAssertEqual(command(8, "c", .command), .copySounds)
    XCTAssertNil(command(1, "s", .command), "⌘S stays Save")
  }

  func testEditorKeys_deleteRemovesTheSelectedSpaceBeforeAPiece() async throws {
    let state = try await makeState()
    XCTAssertTrue(state.split(atTimeline: 2))
    state.updateClip(id: state.clips[1].id, sourceStart: 3)
    state.selectGap(startingAt: 2)

    XCTAssertTrue(state.perform(.deleteSelection))
    XCTAssertFalse(state.hasGaps)
    XCTAssertEqual(state.clips.count, 2)

    XCTAssertTrue(state.perform(.cutTool))
    XCTAssertEqual(state.timelineTool, .cut)
    XCTAssertTrue(state.perform(.selectTool))
    XCTAssertEqual(state.timelineTool, .select)
  }

  // MARK: - Clicks

  func testClick_cutsWithoutAHoverEventAndAgainWithoutMoving() async throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    let state = try await makeState()
    state.timelineTool = .cut
    let window = host(state)
    defer { window.close() }

    // No mouseMoved first: the scissors must not depend on a hover having armed
    // them, or this click would just move the playhead.
    click(at: NSPoint(x: 200, y: 32), in: window)
    XCTAssertEqual(state.clips.count, 2)
    XCTAssertEqual(state.clips.map(\.duration), [2, 2])

    click(at: NSPoint(x: 100, y: 32), in: window)
    XCTAssertEqual(state.clips.count, 3)
    XCTAssertEqual(state.clips.map(\.duration)[0], 1, accuracy: 0.001)
  }

  func testClick_underTheSelectToolSelectsWithoutCutting() async throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    let state = try await makeState()
    state.selectClip(id: nil)
    let window = host(state)
    defer { window.close() }

    click(at: NSPoint(x: 200, y: 32), in: window)
    XCTAssertEqual(state.clips.count, 1)
    XCTAssertEqual(state.selectedClipId, state.clips[0].id)
    XCTAssertEqual(state.currentTime.seconds, 2, accuracy: 0.05)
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

/// A few seconds of solid frames (64×64 unless asked) at 10 fps, for tests that need
/// a real asset.
enum VideoEditorTestVideo {
  static func make(
    in directory: URL,
    named name: String,
    duration: TimeInterval = 4,
    width: Int = 64,
    height: Int = 64
  ) async throws -> URL {
    let url = directory.appendingPathComponent(name)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
      ]
    )
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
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
      CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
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

  /// Pixel size of the first video track, orientation applied.
  static func pixelSize(of url: URL) async throws -> CGSize {
    let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
    let track = try XCTUnwrap(tracks.first)
    let size = try await track.load(.naturalSize).applying(track.load(.preferredTransform))
    return CGSize(width: abs(size.width), height: abs(size.height))
  }
}
