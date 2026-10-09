//
//  VideoEditorVideoTimelineView.swift
//  Matter
//
//  The timeline (brand/editor.html): a ruler with mono labels, then the lanes —
//  video (pieces as frame strips, spaces hatched), zoom, speed, a video
//  project's sounds and music, and audio — each
//  with its icon in the gutter on the left. The playhead is a chalk line through
//  every lane with the time in a chalk pill on top; drag the pill or click the
//  ruler to move it.
//

import AVFoundation
import SwiftUI

/// Timeline view with the ruler, the lanes and the playhead.
struct VideoTimelineView: View {
  let state: VideoEditorState
  @StateObject private var observation: VideoEditorTimelineObservation
  @ObservedObject private var viewport: VideoEditorTimelineViewport
  private let playbackState: VideoEditorPlaybackState

  /// Lane sizes from brand/editor.html.
  static let rulerHeight: CGFloat = 34
  static let videoLaneTop: CGFloat = 30
  static let videoLaneHeight: CGFloat = 96
  static let effectLaneHeight: CGFloat = 26
  static let audioLaneHeight: CGFloat = 46
  /// A video project's Sounds and Music lanes.
  static let soundLaneHeight: CGFloat = 30
  static let musicLaneHeight: CGFloat = 30
  static let laneGap: CGFloat = 10
  static let bottomPadding: CGFloat = 16
  /// Fixed column on the left holding the lane icons.
  static let gutterWidth: CGFloat = 48
  /// Room after the timeline's end so the last piece's grip is not flush.
  static let trailingPadding: CGFloat = 24

  /// Gap kept between the playhead and the viewport edge when auto-following.
  private static let playheadFollowMargin: CGFloat = 24

  @State private var isAudioSettingsOpen = false

  init(state: VideoEditorState) {
    self.state = state
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .container))
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
    self.playbackState = state.playbackState
  }

  private var showsZoomLane: Bool { state.isZoomTrackVisible && !state.isGIF }
  private var showsSpeedLane: Bool { state.isSpeedTrackVisible && !state.isGIF }
  private var showsAudioLane: Bool { !state.isGIF }
  private var showsSoundsLane: Bool { !state.isGIF && (state.project != nil || !state.effectSounds.isEmpty) }
  private var showsMusicLane: Bool { !state.isGIF && (state.project != nil || !state.musicSounds.isEmpty) }

  /// Lanes in order, with the y each one starts at.
  private var lanes: [(lane: Lane, y: CGFloat, height: CGFloat)] {
    var result: [(Lane, CGFloat, CGFloat)] = []
    var y = Self.rulerHeight + Self.videoLaneTop
    result.append((.video, y, Self.videoLaneHeight))
    y += Self.videoLaneHeight
    if showsZoomLane {
      y += Self.laneGap
      result.append((.zoom, y, Self.effectLaneHeight))
      y += Self.effectLaneHeight
    }
    if showsSpeedLane {
      y += Self.laneGap
      result.append((.speed, y, Self.effectLaneHeight))
      y += Self.effectLaneHeight
    }
    if showsSoundsLane {
      y += Self.laneGap
      result.append((.sounds, y, Self.soundLaneHeight))
      y += Self.soundLaneHeight
    }
    if showsMusicLane {
      y += Self.laneGap
      result.append((.music, y, Self.musicLaneHeight))
      y += Self.musicLaneHeight
    }
    if showsAudioLane {
      y += Self.laneGap
      result.append((.audio, y, Self.audioLaneHeight))
      y += Self.audioLaneHeight
    }
    return result
  }

  private var totalHeight: CGFloat {
    (lanes.last.map { $0.y + $0.height } ?? Self.rulerHeight) + Self.bottomPadding
  }

  enum Lane {
    case video, zoom, speed, sounds, music, audio
  }

  var body: some View {
    let _ = observation.revision
    let laneLayout = lanes
    return HStack(spacing: 0) {
      gutter(laneLayout)
        .frame(width: Self.gutterWidth, height: totalHeight, alignment: .topLeading)

      GeometryReader { geometry in
        let viewportWidth = max(0, geometry.size.width - Self.trailingPadding)

        timelineContent(laneLayout)
          .frame(width: viewport.contentWidth, height: totalHeight, alignment: .topLeading)
          .overlay(alignment: .topLeading) {
            TimelinePlayheadView(
              state: state,
              playbackState: playbackState,
              timelineWidth: viewport.contentWidth,
              totalHeight: totalHeight
            )
          }
          .offset(x: -viewport.scrollOffset)
          .frame(width: geometry.size.width, alignment: .topLeading)
          .clipped()
          .background(TimelineScrollCatcher(viewport: viewport))
          .simultaneousGesture(magnificationGesture)
          .onAppear {
            syncViewport(width: viewportWidth)
          }
          .onChange(of: viewportWidth) { newWidth in
            syncViewport(width: newWidth)
          }
          .onChange(of: state.duration) { _ in
            syncViewportDuration()
          }
          .onChange(of: state.clips) { _ in
            syncViewportDuration()
          }
          .onReceive(playbackState.$currentTime) { time in
            followPlayheadIfNeeded(viewport.x(for: CMTimeGetSeconds(time)))
          }
      }
    }
    .frame(height: totalHeight)
    .background(EditorBrand.panel)
  }

  // MARK: - Gutter

  private func gutter(_ laneLayout: [(lane: Lane, y: CGFloat, height: CGFloat)]) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(laneLayout, id: \.lane) { entry in
        laneIcon(entry.lane)
          .frame(width: Self.gutterWidth, height: entry.height)
          .offset(y: entry.y)
      }
    }
  }

  @ViewBuilder
  private func laneIcon(_ lane: Lane) -> some View {
    switch lane {
    case .video:
      gutterGlyph("play.rectangle", help: L10n.VideoEditor.videoLane)
    case .zoom:
      gutterGlyph("plus.magnifyingglass", help: L10n.VideoEditor.zooms)
    case .speed:
      gutterGlyph("gauge.with.dots.needle.67percent", help: L10n.VideoEditor.speeds)
    case .sounds:
      gutterGlyph("speaker.wave.2", help: L10n.VideoProject.soundsLaneHint)
    case .music:
      gutterGlyph("music.quarternote.3", help: L10n.VideoProject.musicLaneHint)
    case .audio:
      Button {
        isAudioSettingsOpen.toggle()
      } label: {
        gutterGlyph(
          state.exportSettings.audioMode == .mute ? "speaker.slash" : "music.note",
          help: L10n.VideoEditor.audioSettingsHint,
          isOn: isAudioSettingsOpen
        )
      }
      .buttonStyle(.plain)
      .popover(isPresented: $isAudioSettingsOpen, arrowEdge: .trailing) {
        VideoEditorExportSettingsDrawer(state: state, tab: .audio) {
          isAudioSettingsOpen = false
        }
        .frame(width: 360)
      }
    }
  }

  private func gutterGlyph(_ systemName: String, help: String, isOn: Bool = false) -> some View {
    Image(systemName: systemName)
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(isOn ? EditorBrand.chalk : EditorBrand.ink40)
      .frame(width: 22, height: 22)
      .contentShape(Rectangle())
      .help(help)
  }

  // MARK: - Content

  private func timelineContent(_ laneLayout: [(lane: Lane, y: CGFloat, height: CGFloat)]) -> some View {
    let contentWidth = viewport.contentWidth

    return ZStack(alignment: .topLeading) {
      TimelineRulerView(duration: state.timelineDuration, timelineWidth: contentWidth, visibleRange: renderRange)
        .contentShape(Rectangle())
        .gesture(scrubGesture(timelineWidth: contentWidth))

      ForEach(laneLayout, id: \.lane) { entry in
        lane(entry.lane, height: entry.height, width: contentWidth)
          .offset(y: entry.y)
      }
    }
  }

  @ViewBuilder
  private func lane(_ lane: Lane, height: CGFloat, width: CGFloat) -> some View {
    switch lane {
    case .video:
      if state.isGIF {
        VideoTimelineFrameStrip(
          thumbnails: state.frameThumbnails,
          isLoading: state.isExtractingFrames
        )
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(scrubGesture(timelineWidth: width))
      } else {
        VideoEditorClipStripView(
          state: state,
          thumbnailCache: state.clipThumbnailCache,
          timelineWidth: width,
          trackHeight: height,
          visibleRange: renderRange
        )
        .equatable()
        .frame(height: height)
      }
    case .zoom:
      ZoomTimelineTrack(state: state, timelineWidth: width, visibleRange: renderRange).equatable()
    case .speed:
      SpeedTimelineTrack(state: state, timelineWidth: width, visibleRange: renderRange).equatable()
    case .sounds:
      VideoEditorSoundLaneView(
        state: state, content: .effects, timelineWidth: width, height: height, visibleRange: renderRange
      )
    case .music:
      VideoEditorSoundLaneView(
        state: state, content: .music, timelineWidth: width, height: height, visibleRange: renderRange
      )
    case .audio:
      VideoEditorAudioLaneView(state: state, timelineWidth: width, height: height, visibleRange: renderRange)
    }
  }

  /// One viewport of overscan on either side preserves smooth panning.
  private var renderRange: ClosedRange<CGFloat> {
    let leading = min(viewport.contentWidth, max(0, viewport.scrollOffset - viewport.viewportWidth))
    let trailing = max(leading, min(viewport.contentWidth, viewport.scrollOffset + 2 * viewport.viewportWidth))
    return leading ... trailing
  }

  // MARK: - Viewport Sync

  private func syncViewport(width: CGFloat) {
    viewport.viewportWidth = width
    syncViewportDuration()
  }

  private func syncViewportDuration() {
    viewport.durationSeconds = max(0, CMTimeGetSeconds(state.timelineDuration))
    viewport.clampScroll()
  }

  // MARK: - Playhead Follow

  private func followPlayheadIfNeeded(_ contentX: CGFloat) {
    guard playbackState.isPlaying, !playbackState.isScrubbing else { return }
    guard let target = viewport.targetScrollToKeepVisible(
      contentX: contentX,
      margin: Self.playheadFollowMargin
    ) else { return }
    viewport.scrollOffset = target
  }

  // MARK: - Pinch Zoom

  /// Pinch zooms around the playhead so the moment being edited stays put.
  private var magnificationGesture: some Gesture {
    MagnificationGesture()
      .onChanged { value in
        if pinchBaselineZoom == nil {
          pinchBaselineZoom = viewport.zoomLevel
          pinchAnchorTime = CMTimeGetSeconds(playbackState.currentTime)
        }
        guard let baseline = pinchBaselineZoom else { return }
        viewport.setZoom(
          baseline * value,
          keepingTimeAtViewportX: pinchAnchorTime ?? 0,
          anchorViewportX: anchorViewportX(for: pinchAnchorTime ?? 0)
        )
      }
      .onEnded { _ in
        pinchBaselineZoom = nil
        pinchAnchorTime = nil
      }
  }

  @State private var pinchBaselineZoom: CGFloat?
  @State private var pinchAnchorTime: TimeInterval?

  private func anchorViewportX(for time: TimeInterval) -> CGFloat {
    let x = viewport.x(for: time) - viewport.scrollOffset
    return max(0, min(x, max(0, viewport.viewportWidth)))
  }

  // MARK: - Scrub Gesture

  private func scrubGesture(timelineWidth: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        if !state.playbackState.isScrubbing {
          state.startScrubbing()
        }
        state.scrub(to: Self.time(atX: value.location.x, timelineWidth: timelineWidth, state: state))
      }
      .onEnded { _ in
        state.endScrubbing()
      }
  }

  /// Time → x on every lane: the inverse of `time(atX:)`, the same mapping the
  /// playhead and the video strip use.
  static func x(for seconds: TimeInterval, timelineWidth: CGFloat, state: VideoEditorState) -> CGFloat {
    let axisSeconds = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
    return CGFloat(seconds / axisSeconds) * timelineWidth
  }

  static func time(atX x: CGFloat, timelineWidth: CGFloat, state: VideoEditorState) -> CMTime {
    let axisSeconds = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
    let progress = max(0, min(x / max(timelineWidth, 0.0001), 1))
    return CMTime(seconds: progress * axisSeconds, preferredTimescale: 600)
  }
}

// MARK: - Playhead

/// A chalk line through every lane with the time in a chalk pill on top. The pill
/// is the handle: drag it to scrub.
private struct TimelinePlayheadView: View {
  let state: VideoEditorState
  @ObservedObject var playbackState: VideoEditorPlaybackState
  let timelineWidth: CGFloat
  let totalHeight: CGFloat

  private static let pillTop: CGFloat = 2
  private static let pillHeight: CGFloat = 22
  private static let lineTop: CGFloat = 26

  var body: some View {
    let x = playheadX
    ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(EditorBrand.chalk)
        .frame(width: 2, height: max(0, totalHeight - Self.lineTop))
        .offset(x: x - 1, y: Self.lineTop)
        .allowsHitTesting(false)

      PlayheadArrowCap()
        .fill(EditorBrand.chalk)
        .frame(width: 10, height: 5)
        .offset(x: x - 5, y: Self.pillTop + Self.pillHeight)
        .allowsHitTesting(false)

      // The pill stays whole at the timeline's ends; its arrow stays on the line.
      pill
        .fixedSize()
        .alignmentGuide(.leading) { $0.width / 2 }
        .offset(x: max(Self.pillHalfWidth, min(x, timelineWidth - Self.pillHalfWidth)), y: Self.pillTop)
    }
    .frame(width: timelineWidth, height: totalHeight, alignment: .topLeading)
    .coordinateSpace(name: Self.space)
  }

  private static let pillHalfWidth: CGFloat = 28

  private var pill: some View {
    Text(EditorBrand.clock(CMTimeGetSeconds(playbackState.currentTime)))
      .font(EditorBrand.mono(11.5))
      .monospacedDigit()
      .foregroundStyle(Color.black)
      .padding(.horizontal, 9)
      .frame(height: Self.pillHeight)
      .background(EditorBrand.chalk)
      .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
        .onChanged { value in
          if !playbackState.isScrubbing { state.startScrubbing() }
          state.scrub(to: VideoTimelineView.time(atX: value.location.x, timelineWidth: timelineWidth, state: state))
        }
        .onEnded { _ in state.endScrubbing() }
    )
    .onHover { hovering in
      if hovering { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
    }
    .help(L10n.VideoEditor.playheadHint)
  }

  private static let space = "VideoEditorPlayhead"

  private var playheadX: CGFloat {
    let durationSeconds = CMTimeGetSeconds(state.timelineDuration)
    guard durationSeconds > 0 else { return 0 }
    let progress = CMTimeGetSeconds(playbackState.currentTime) / durationSeconds
    return CGFloat(max(0, min(progress, 1))) * timelineWidth
  }
}

/// Downward-pointing triangle under the time pill; its apex sits on the line.
private struct PlayheadArrowCap: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
    path.closeSubpath()
    return path
  }
}
