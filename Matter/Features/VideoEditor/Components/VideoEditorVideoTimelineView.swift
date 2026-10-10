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
  /// Fixed column on the left holding the lane icons…
  static let compactGutterWidth: CGFloat = 48
  /// …and, when the video has sound tracks, their names, M / S and levels.
  static let trackGutterWidth: CGFloat = 132
  /// Room after the timeline's end so the last piece's grip is not flush.
  static let trailingPadding: CGFloat = 24

  /// Gap kept between the playhead and the viewport edge when auto-following.
  private static let playheadFollowMargin: CGFloat = 24

  @State private var isAudioSettingsOpen = false

  /// Height the timeline has (the divider above it sets it); nil lays the
  /// lanes out at their natural sizes.
  let availableHeight: CGFloat?

  init(state: VideoEditorState, availableHeight: CGFloat? = nil) {
    self.state = state
    self.availableHeight = availableHeight
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .container))
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
    self.playbackState = state.playbackState
  }

  private var showsZoomLane: Bool { state.isZoomTrackVisible && !state.isGIF }
  private var showsSpeedLane: Bool { state.isSpeedTrackVisible && !state.isGIF }
  /// The recording's own sound. A silent recording (a project's video) has
  /// nothing to show, so the lane goes.
  private var showsAudioLane: Bool { !state.isGIF && (!state.audioTrackRoles.isEmpty || state.hasInsertedClips) }
  private var soundTracks: [VideoEditorSoundTrack] { state.isGIF ? [] : state.soundTracks }
  private var showsMusicLane: Bool { !state.isGIF && (state.project != nil || !state.musicSounds.isEmpty) }
  private var gutterWidth: CGFloat {
    soundTracks.isEmpty && !showsMusicLane ? Self.compactGutterWidth : Self.trackGutterWidth
  }

  /// One row of the timeline: its natural height and the least it may be
  /// squeezed to when the divider above the timeline is pulled down.
  struct RowSize: Equatable {
    var natural: CGFloat
    var minimum: CGFloat
  }

  /// Lanes in order, with the y each one starts at, fitted to the available
  /// height: rows shrink together towards their minimums, and below that the
  /// timeline scrolls.
  private var lanes: [(lane: Lane, y: CGFloat, height: CGFloat)] {
    var rows: [(lane: Lane?, size: RowSize)] = [(nil, RowSize(natural: Self.videoLaneTop, minimum: 18))]
    rows.append((.video, RowSize(natural: Self.videoLaneHeight, minimum: 40)))
    func add(_ lane: Lane, _ size: RowSize) {
      rows.append((nil, RowSize(natural: Self.laneGap, minimum: 4)))
      rows.append((lane, size))
    }
    if showsZoomLane { add(.zoom, RowSize(natural: Self.effectLaneHeight, minimum: Self.effectLaneHeight)) }
    if showsSpeedLane { add(.speed, RowSize(natural: Self.effectLaneHeight, minimum: Self.effectLaneHeight)) }
    for track in soundTracks { add(.soundTrack(track.id), RowSize(natural: Self.soundLaneHeight, minimum: 22)) }
    if showsMusicLane { add(.music, RowSize(natural: Self.musicLaneHeight, minimum: 22)) }
    if showsAudioLane { add(.audio, RowSize(natural: Self.audioLaneHeight, minimum: 24)) }

    let heights = Self.fit(
      rows.map(\.size),
      into: availableHeight.map { $0 - Self.rulerHeight - Self.bottomPadding }
    )
    var result: [(Lane, CGFloat, CGFloat)] = []
    var y = Self.rulerHeight
    for (row, height) in zip(rows, heights) {
      if let lane = row.lane { result.append((lane, y, height)) }
      y += height
    }
    return result
  }

  /// Heights for rows in `available` points: natural when they fit, else each
  /// squeezed by the same share of its slack, never below its minimum.
  static func fit(_ rows: [RowSize], into available: CGFloat?) -> [CGFloat] {
    let natural = rows.reduce(0) { $0 + $1.natural }
    let minimum = rows.reduce(0) { $0 + $1.minimum }
    guard let available, available < natural, natural > minimum else { return rows.map(\.natural) }
    let share = max(0, min(1, (available - minimum) / (natural - minimum)))
    return rows.map { $0.minimum + ($0.natural - $0.minimum) * share }
  }

  private var totalHeight: CGFloat {
    (lanes.last.map { $0.y + $0.height } ?? Self.rulerHeight) + Self.bottomPadding
  }

  enum Lane: Hashable {
    case video, zoom, speed, music, audio
    /// One effect track of a video project (clicks, keys…, or one added by hand).
    case soundTrack(String)
  }

  var body: some View {
    let _ = observation.revision
    let laneLayout = lanes
    let height = totalHeight
    // Squeezed past every row's minimum: the lanes scroll.
    if let availableHeight, height > availableHeight + 0.5 {
      ScrollView(.vertical) {
        timelineBody(laneLayout)
      }
      .scrollIndicators(.visible)
      .overlay(alignment: .topTrailing) { zoomControl }
    } else {
      timelineBody(laneLayout)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .topTrailing) { zoomControl }
    }
  }

  // MARK: - Zoom (the ruler's right end)

  private var zoomControl: some View {
    VideoEditorTimelineZoomSlider(state: state)
      .padding(.trailing, 8)
      .padding(.top, 5)
  }

  private func timelineBody(_ laneLayout: [(lane: Lane, y: CGFloat, height: CGFloat)]) -> some View {
    HStack(spacing: 0) {
      gutter(laneLayout)
        .frame(width: gutterWidth, height: totalHeight, alignment: .topLeading)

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

  /// Where the selection's floating actions go: just above the first selected
  /// sound, on the lane it belongs to.
  private func selectionToolbarPosition(
    _ laneLayout: [(lane: Lane, y: CGFloat, height: CGFloat)],
    width: CGFloat
  ) -> CGPoint? {
    guard let primary = state.selectedSounds.first,
          let entry = laneLayout.first(where: { $0.lane == (primary.isMusic ? .music : .soundTrack(primary.trackID)) })
    else { return nil }
    let starts = state.selectedSounds
      .filter { $0.trackID == primary.trackID }
      .compactMap { state.soundSequenceRange(for: $0)?.lowerBound }
    guard let first = starts.min() else { return nil }
    let visibleLeft = viewport.scrollOffset + 2
    let visibleRight = viewport.scrollOffset + viewport.viewportWidth - VideoEditorSoundSelectionToolbar.width - 2
    let x = max(visibleLeft, min(Self.x(for: first, timelineWidth: width, state: state), max(visibleLeft, visibleRight)))
    return CGPoint(x: x, y: max(Self.rulerHeight, entry.y - VideoEditorSoundSelectionToolbar.height - 3))
  }

  // MARK: - Gutter

  private func gutter(_ laneLayout: [(lane: Lane, y: CGFloat, height: CGFloat)]) -> some View {
    ZStack(alignment: .topLeading) {
      // REC and «+ Track» in the ruler's row, over the track names.
      if state.project != nil, !state.isGIF {
        HStack(spacing: 0) {
          Button {
            state.isRecordPanelOpen.toggle()
          } label: {
            HStack(spacing: 5) {
              Rectangle().fill(EditorBrand.selection).frame(width: 7, height: 7)
                .opacity(state.isRecording ? 0.35 : 1)
              Text(L10n.VideoProject.record.uppercased())
            }
            .font(EditorBrand.mono(9))
            .tracking(0.6)
            .foregroundStyle(state.isRecording ? EditorBrand.selection : EditorBrand.ink80)
            .frame(width: gutterWidth / 2, height: Self.rulerHeight)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(L10n.VideoProject.recordTitle + " (R)")
          .popover(isPresented: Binding(get: { state.isRecordPanelOpen }, set: { state.isRecordPanelOpen = $0 }), arrowEdge: .trailing) {
            VideoEditorRecordPanel(state: state)
          }
          Button {
            state.addSoundTrack()
          } label: {
            Text("+ " + L10n.VideoProject.trackShort.uppercased())
              .font(EditorBrand.mono(9))
              .tracking(0.6)
              .foregroundStyle(EditorBrand.ink50)
              .frame(width: gutterWidth / 2, height: Self.rulerHeight)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(L10n.VideoProject.newTrack)
        }
      }
      ForEach(laneLayout, id: \.lane) { entry in
        laneIcon(entry.lane, height: entry.height)
          .frame(width: gutterWidth, height: entry.height)
          .offset(y: entry.y)
      }
    }
  }

  @ViewBuilder
  private func laneIcon(_ lane: Lane, height: CGFloat) -> some View {
    switch lane {
    case .video:
      gutterGlyph("play.rectangle", help: L10n.VideoEditor.videoLane)
    case .zoom:
      gutterGlyph("plus.magnifyingglass", help: L10n.VideoEditor.zooms)
    case .speed:
      gutterGlyph("gauge.with.dots.needle.67percent", help: L10n.VideoEditor.speeds)
    case .soundTrack(let id):
      if let track = soundTracks.first(where: { $0.id == id }) {
        VideoEditorLaneHeader(state: state, track: track, height: height)
      }
    case .music:
      VideoEditorLaneHeader(state: state, track: state.musicTrack, height: height)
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
        lane(entry.lane, height: entry.height, width: contentWidth, y: entry.y, layout: laneLayout)
          .offset(y: entry.y)
      }

      // The selected sounds' actions, floating over the lane above them.
      if let position = selectionToolbarPosition(laneLayout, width: contentWidth) {
        VideoEditorSoundSelectionToolbar(state: state)
          .offset(x: position.x, y: position.y)
      }
    }
  }

  @ViewBuilder
  private func lane(
    _ lane: Lane,
    height: CGFloat,
    width: CGFloat,
    y: CGFloat,
    layout: [(lane: Lane, y: CGFloat, height: CGFloat)]
  ) -> some View {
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
    case .soundTrack(let id):
      VideoEditorSoundLaneView(
        state: state, content: .effects(track: id), timelineWidth: width, height: height, visibleRange: renderRange,
        laneY: y, trackAt: Self.trackFinder(layout)
      )
    case .music:
      VideoEditorSoundLaneView(
        state: state, content: .music, timelineWidth: width, height: height, visibleRange: renderRange,
        laneY: y, trackAt: Self.trackFinder(layout)
      )
    case .audio:
      VideoEditorAudioLaneView(state: state, timelineWidth: width, height: height, visibleRange: renderRange)
    }
  }

  /// The effect track under a y of the timeline's content (for a drag that
  /// moves sounds up or down a track), nil off the effect tracks.
  static func trackFinder(_ layout: [(lane: Lane, y: CGFloat, height: CGFloat)]) -> (CGFloat) -> String? {
    { y in
      for entry in layout {
        guard case .soundTrack(let id) = entry.lane else { continue }
        // The gap above a track belongs to it, so there is no dead band.
        if y >= entry.y - laneGap, y < entry.y + entry.height { return id }
      }
      return nil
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

// MARK: - Zoom

/// The timeline's zoom, at the ruler's right end: a slider and Fit. Pinch and
/// ⌘= / ⌘- / ⌘0 drive the same viewport.
struct VideoEditorTimelineZoomSlider: View {
  let state: VideoEditorState
  @ObservedObject private var viewport: VideoEditorTimelineViewport

  init(state: VideoEditorState) {
    self.state = state
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
  }

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "minus.magnifyingglass")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(EditorBrand.ink40)
      Slider(
        value: Binding(
          get: { Double(log(max(1, viewport.zoomLevel))) },
          set: { value in
            viewport.setZoom(CGFloat(exp(value)), anchorTime: CMTimeGetSeconds(state.currentTime))
          }
        ),
        in: 0 ... Double(log(max(1.0001, viewport.effectiveMaxZoom)))
      )
      .controlSize(.mini)
      .tint(EditorBrand.chalk)
      .frame(width: 96)
      .help(L10n.VideoEditorTimeline.zoomIn)
      Image(systemName: "plus.magnifyingglass")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(EditorBrand.ink40)
      Button(L10n.VideoEditorTimeline.fit) { viewport.fit() }
        .buttonStyle(.plain)
        .font(EditorBrand.mono(9.5))
        .foregroundStyle(viewport.isFit ? EditorBrand.ink40 : EditorBrand.chalk)
    }
    .padding(.horizontal, 8)
    .frame(height: 22)
    .background(EditorBrand.panel.opacity(0.92))
    .overlay(Rectangle().strokeBorder(EditorBrand.hairline, lineWidth: 1))
  }
}
