//
//  VideoEditorClipStripView.swift
//  Matter
//
//  The timeline's video lane: each piece is a strip of frames at its own position,
//  named in a chip above it, and the space between pieces is hatched with its
//  length. Black and chalk, hard edges; orange marks the selection.
//
//  Two tools, like every editor. Select (V) picks a piece or a space, trims a piece
//  by its grips (the piece stays in place, so a trim leaves space), and drags a
//  piece to reorder. Cut (C) shows a dashed chalk line with the scissors and the
//  time under the pointer over a piece; a click splits there.
//
//  Right-click a space to remove it (or every space); right-click a piece to cut at
//  the playhead, delete it, or remove all space.
//

import AppKit
import AVFoundation
import SwiftUI

struct VideoEditorClipStripView: View, Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.thumbnailCache === rhs.thumbnailCache
      && lhs.timelineWidth == rhs.timelineWidth && lhs.trackHeight == rhs.trackHeight
      && lhs.visibleRange == rhs.visibleRange
  }
  let state: VideoEditorState
  @StateObject private var observation: VideoEditorTimelineObservation
  @ObservedObject var thumbnailCache: VideoEditorClipThumbnailCache

  let timelineWidth: CGFloat
  let trackHeight: CGFloat
  let visibleRange: ClosedRange<CGFloat>?

  init(
    state: VideoEditorState,
    thumbnailCache: VideoEditorClipThumbnailCache,
    timelineWidth: CGFloat,
    trackHeight: CGFloat,
    visibleRange: ClosedRange<CGFloat>? = nil
  ) {
    self.state = state
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .clips))
    _thumbnailCache = ObservedObject(wrappedValue: thumbnailCache)
    self.timelineWidth = timelineWidth
    self.trackHeight = trackHeight
    self.visibleRange = visibleRange
  }

  /// Visual separation between neighbouring pieces. Purely cosmetic — the blocks
  /// still occupy their exact time spans, the gap is taken out of each block's width.
  fileprivate static let clipGap: CGFloat = 4
  /// Grip at each end of a piece; the frames sit between the two.
  static let gripWidth: CGFloat = 10
  /// Inset of the hatched space from the lane's top and bottom.
  private static let spaceInset: CGFloat = 8
  /// Height of the name chip above a piece, and its gap to the piece.
  static let chipHeight: CGFloat = 20
  /// A piece's shape, as the studio's clips: small rounded corners.
  static let pieceShape = Radius.rect(Radius.controlS)
  static let chipGap: CGFloat = 6
  /// Pointer travel before a press turns from "select" into "reorder".
  private static let reorderThreshold: CGFloat = 6
  private static let coordinateSpace = "VideoEditorClipStrip"

  @State private var drag: DragSession?
  /// Pointer x while the Cut tool is over a piece; nil hides the cut line.
  @State private var cutHoverX: CGFloat?

  /// One in-flight pointer gesture on a clip body.
  private struct DragSession {
    let clipId: UUID
    let fromIndex: Int
    var translation: CGFloat = 0
    /// Stays false until the pointer passes `reorderThreshold`, which keeps a plain
    /// click behaving as select-and-seek rather than a zero-distance reorder.
    var isReordering = false
    /// A drag on a single-clip sequence scrubs the playhead — there is nothing
    /// to reorder yet, so horizontal travel means "move the playhead with me".
    var isScrubbing = false
    /// Set by an edge-grip trim drag so body gestures leave the session alone.
    var isTrimming = false
    /// Whether the press began under the Cut tool over a cuttable spot.
    var wasCutArmed = false
    var targetIndex: Int
    /// In/out points as they stood when a trim drag began. Translation is cumulative,
    /// so it must be applied to a fixed anchor rather than to the live clip — which
    /// SwiftUI may have already re-rendered mid-gesture.
    var anchorStart: TimeInterval = 0
    var anchorEnd: TimeInterval = 0
    /// Pointer x in the strip's stable coordinate space when the trim drag began.
    var anchorX: CGFloat = 0
  }

  /// Time ↔ x on the strip, which spans the whole timeline.
  struct Geometry {
    let timelineWidth: CGFloat
    let axisDuration: TimeInterval

    init(timelineWidth: CGFloat, timelineDuration: TimeInterval) {
      self.timelineWidth = timelineWidth
      axisDuration = max(0.0001, timelineDuration)
    }

    var pixelsPerSecond: CGFloat {
      timelineWidth / CGFloat(axisDuration)
    }

    func x(for time: TimeInterval) -> CGFloat {
      CGFloat(time / axisDuration) * timelineWidth
    }

    func seconds(at contentX: CGFloat) -> TimeInterval {
      TimeInterval(contentX / max(pixelsPerSecond, 0.0001))
    }

    /// Visible block of a placement: its span less the cosmetic gap.
    func block(for placement: TimelineSequence.Placement) -> (start: CGFloat, width: CGFloat) {
      let width = max(4, x(for: placement.end) - x(for: placement.start) - VideoEditorClipStripView.clipGap)
      return (x(for: placement.start) + VideoEditorClipStripView.clipGap / 2, width)
    }
  }

  private var geometry: Geometry {
    Geometry(timelineWidth: timelineWidth, timelineDuration: CMTimeGetSeconds(state.timelineDuration))
  }

  private var pixelsPerSecond: CGFloat {
    geometry.pixelsPerSecond
  }

  private func x(for time: TimeInterval) -> CGFloat {
    geometry.x(for: time)
  }

  private var isCutTool: Bool {
    state.timelineTool == .cut
  }

  // MARK: - Body

  var body: some View {
    let _ = observation.revision
    return ZStack(alignment: .topLeading) {
      Color.clear

      if state.isExtractingFrames, state.frameThumbnails.isEmpty {
        loadingRow
      } else {
        ForEach(state.gaps, id: \.self) { gap in
          spaceBlock(gap)
        }
        ForEach(renderedPlacements) { placement in
          clipBlock(placement)
        }
      }
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .topLeading)
    .overlay(alignment: .topLeading) {
      if let cutHoverX {
        cutLine(at: cutHoverX)
      }
    }
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        cutHoverX = isCutArmed(at: location) ? location.x : nil
      case .ended:
        cutHoverX = nil
      }
    }
    .coordinateSpace(name: Self.coordinateSpace)
    .onAppear { preloadInsertedThumbnails() }
    .onChange(of: state.clips) { _ in preloadInsertedThumbnails() }
  }

  private var renderedPlacements: [TimelineSequence.Placement] {
    guard let visibleRange else { return state.placements }
    return state.placements.filter { placement in
      placement.clip.id == drag?.clipId || placement.clip.id == state.selectedClipId
        || (x(for: placement.end) >= visibleRange.lowerBound && x(for: placement.start) <= visibleRange.upperBound)
    }
  }

  private var loadingRow: some View {
    HStack(spacing: 8) {
      Spacer()
      ProgressView().scaleEffect(0.6)
      Text(L10n.VideoEditorTimeline.extractingFrames)
        .font(EditorBrand.sans(12))
        .foregroundStyle(EditorBrand.quiet)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Space

  /// Space left by a trim: hatched, with its length; click selects it, right-click
  /// removes it.
  @ViewBuilder
  private func spaceBlock(_ gap: TimelineSequence.Gap) -> some View {
    let isSelected = state.selectedGap == gap
    let start = x(for: gap.start)
    let width = max(2, x(for: gap.end) - start)
    let height = max(0, trackHeight - Self.spaceInset * 2)

    ZStack {
      HatchPattern(spacing: 12, lineWidth: 6)
        .fill(EditorBrand.ink(isSelected ? 0.16 : 0.07))
        .clipped()
      Self.pieceShape
        .strokeBorder(
          isSelected ? EditorBrand.selection : EditorBrand.ink(0.22),
          style: StrokeStyle(lineWidth: 1, dash: isSelected ? [] : [4, 3])
        )
      if width > 34 {
        Text(String(format: "%.1f s", gap.duration))
          .font(EditorBrand.mono(11))
          .foregroundStyle(isSelected ? EditorBrand.selection : EditorBrand.quiet)
          .lineLimit(1)
          .padding(.horizontal, 4)
          .background(EditorBrand.panel)
      }
    }
    .frame(width: width, height: height)
    .clipShape(Self.pieceShape)
    .contentShape(Rectangle())
    .offset(x: start, y: Self.spaceInset)
    .onTapGesture { location in
      state.selectGap(startingAt: gap.start)
      let time = gap.start + TimeInterval(location.x / max(pixelsPerSecond, 0.0001))
      state.seek(to: CMTime(seconds: min(time, gap.end), preferredTimescale: 600))
    }
    .contextMenu {
      Button(L10n.VideoEditor.removeSpace) {
        state.removeGap(gap)
      }
      .keyboardShortcut(.delete, modifiers: [])

      Button(L10n.VideoEditor.removeAllSpace) {
        state.removeAllGaps()
      }
    }
    .help(L10n.VideoEditor.spaceHint)
    .accessibilityElement()
    .accessibilityLabel(L10n.VideoEditor.spaceAccessibilityLabel(String(format: "%.1f", gap.duration)))
    .accessibilityIdentifier("video-editor.space.\(Int(gap.start * 1000))")
  }

  // MARK: - Clip Block

  @ViewBuilder
  private func clipBlock(_ placement: TimelineSequence.Placement) -> some View {
    let clip = placement.clip
    let isSelected = state.selectedClipId == clip.id
    let isDragging = drag?.clipId == clip.id && drag?.isReordering == true
    let block = geometry.block(for: placement)
    let width = block.width
    let showsGrips = width >= Self.gripWidth * 2 + 6

    ZStack(alignment: .leading) {
      (isSelected ? EditorBrand.pieceSelected : EditorBrand.piece)

      thumbnails(for: placement, blockWidth: width)
        .padding(.vertical, 4)
        .padding(.horizontal, showsGrips ? Self.gripWidth : 0)

      if showsGrips {
        grip(isSelected: isSelected)
        grip(isSelected: isSelected)
          .offset(x: width - Self.gripWidth)
      }

      Self.pieceShape
        .strokeBorder(
          isSelected ? EditorBrand.selection : EditorBrand.hairline,
          lineWidth: isSelected ? 2 : 1
        )
        .allowsHitTesting(false)
    }
    .frame(width: width, height: trackHeight)
    .clipShape(Self.pieceShape)
    // The frames are visual content only. Keep the entire block as one reliable
    // pointer target, including cells whose image has transparent areas.
    .contentShape(Rectangle())
    .overlay(alignment: .topLeading) {
      nameChip(placement, width: width, isSelected: isSelected)
        .offset(y: -(Self.chipHeight + Self.chipGap))
        .allowsHitTesting(false)
    }
    .overlay(alignment: .leading) {
      if showsGrips, !isCutTool {
        trimHandle(clip: clip, isLeading: true)
      }
    }
    .overlay(alignment: .trailing) {
      if showsGrips, !isCutTool {
        trimHandle(clip: clip, isLeading: false)
      }
    }
    .shadow(color: .black.opacity(isDragging ? 0.6 : 0), radius: isDragging ? 8 : 0)
    .opacity(isDragging ? 0.85 : 1)
    .offset(x: block.start + (isDragging ? (drag?.translation ?? 0) : 0))
    .zIndex(isDragging ? 2 : (isSelected ? 1 : 0))
    .gesture(bodyGesture(placement))
    .contextMenu { contextMenu(placement) }
    .accessibilityIdentifier("video-editor.clip-item.\(clip.id.uuidString)")
    .help(tooltip(for: clip))
  }

  /// The piece's name and length in a chip above it; orange when selected.
  private func nameChip(_ placement: TimelineSequence.Placement, width: CGFloat, isSelected: Bool) -> some View {
    HStack(spacing: 6) {
      Image(systemName: "film")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(isSelected ? EditorBrand.onSelection : EditorBrand.soft)
      Text(name(of: placement.clip))
        .font(EditorBrand.label(11))
        .foregroundStyle(isSelected ? EditorBrand.onSelection : EditorBrand.ink94)
        .lineLimit(1)
      Text(EditorBrand.clock(placement.duration))
        .font(EditorBrand.mono(11))
        .foregroundStyle(isSelected ? EditorBrand.onSelection.opacity(0.6) : EditorBrand.quiet)
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.leading, 6)
    .padding(.trailing, 8)
    .frame(height: Self.chipHeight)
    .background(isSelected ? EditorBrand.selection : EditorBrand.ink(0.08), in: Radius.controlRect(forHeight: Self.chipHeight))
    .fixedSize()
    .frame(maxWidth: max(0, width), alignment: .leading)
    .clipped()
  }

  /// The grip at a piece's edge: a short bar, orange when the piece is selected.
  private func grip(isSelected: Bool) -> some View {
    ZStack {
      if isSelected { EditorBrand.selection }
      Capsule()
        .fill(isSelected ? EditorBrand.onSelection : EditorBrand.ink(0.35))
        .frame(width: 2, height: 22)
    }
    .frame(width: Self.gripWidth, height: trackHeight)
    .allowsHitTesting(false)
  }

  /// What a piece is called: the inserted file's name, or the recording's.
  private func name(of clip: TimelineClip) -> String {
    if let url = clip.url {
      return url.deletingPathExtension().lastPathComponent
    }
    let primaries = state.clips.filter(\.isPrimary)
    guard primaries.count > 1, let index = primaries.firstIndex(where: { $0.id == clip.id }) else {
      return L10n.VideoEditor.clipPrimaryLabel
    }
    return "\(L10n.VideoEditor.clipPrimaryLabel) \(index + 1)"
  }

  // MARK: - Thumbnails

  /// Frames for a piece's own source window, tiled from the source strip so each
  /// frame stays under the moment it belongs to however the piece is trimmed.
  @ViewBuilder
  private func thumbnails(for placement: TimelineSequence.Placement, blockWidth: CGFloat) -> some View {
    let clip = placement.clip
    let images = images(for: clip)

    if images.isEmpty || clip.duration <= 0 || clip.sourceDuration <= 0 {
      EditorBrand.ink(0.04)
    } else {
      GeometryReader { proxy in
        let width = proxy.size.width
        let height = proxy.size.height
        let scale = width / CGFloat(clip.duration)
        let fullWidth = scale * CGFloat(clip.sourceDuration)
        let cellWidth = fullWidth / CGFloat(images.count)
        let sourceOffset = scale * CGFloat(clip.sourceStart)
        let blockStart = x(for: placement.start) + Self.clipGap / 2 + Self.gripWidth
        let localLower = max(0, (visibleRange?.lowerBound ?? blockStart) - blockStart)
        let localUpper = min(width, (visibleRange?.upperBound ?? (blockStart + width)) - blockStart)
        let safeCell = max(CGFloat.leastNonzeroMagnitude, cellWidth)
        let first = max(0, min(images.count, Int(floor((sourceOffset + localLower) / safeCell))))
        let last = max(first, min(images.count, Int(ceil((sourceOffset + max(localLower, localUpper)) / safeCell))))
        HStack(spacing: 0) {
          Color.clear.frame(width: CGFloat(first) * cellWidth)
          ForEach(first ..< last, id: \.self) { index in
            Image(nsImage: images[index])
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: cellWidth, height: height)
              .clipped()
              .overlay(alignment: .leading) {
                Rectangle().fill(Color.black.opacity(0.55)).frame(width: 1)
              }
          }
        }
        .frame(width: fullWidth, alignment: .leading)
        .offset(x: -sourceOffset)
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
      }
    }
  }

  private func images(for clip: TimelineClip) -> [NSImage] {
    switch clip.source {
    case .primary:
      state.frameThumbnails
    case .file(let url):
      thumbnailCache.strip(for: url)
    }
  }

  private func preloadInsertedThumbnails() {
    for clip in state.clips {
      if case .file(let url) = clip.source {
        thumbnailCache.ensureLoaded(for: url)
      }
    }
  }

  // MARK: - Trim Handles

  /// Grab area over a grip. Dragging it moves the piece's in/out point within its own
  /// source; the piece keeps its other edge where it is, so the time it gives up
  /// stays visible as space.
  private func trimHandle(clip: TimelineClip, isLeading: Bool) -> some View {
    Color.clear
      .frame(width: Self.gripWidth + 4, height: trackHeight)
      .contentShape(Rectangle())
      .highPriorityGesture(trimGesture(clip: clip, isLeading: isLeading))
      .onHover { hovering in
        if hovering {
          NSCursor.resizeLeftRight.set()
        } else {
          NSCursor.arrow.set()
        }
      }
      .help(isLeading ? L10n.VideoEditor.clipTrimStartHint : L10n.VideoEditor.clipTrimEndHint)
  }

  private func trimGesture(clip: TimelineClip, isLeading: Bool) -> some Gesture {
    // A small travel minimum keeps a jittery click from nudging the in/out point.
    // The named space is the strip itself, which never moves — the handle does,
    // and measuring there would make the drag's own output corrupt its input.
    DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        if drag == nil {
          state.selectClip(id: clip.id)
          state.beginClipTrim(id: clip.id)
          drag = DragSession(
            clipId: clip.id,
            fromIndex: 0,
            isTrimming: true,
            targetIndex: 0,
            anchorStart: clip.sourceStart,
            anchorEnd: clip.sourceEnd,
            anchorX: value.startLocation.x
          )
        }
        guard let session = drag, session.clipId == clip.id, session.isTrimming, pixelsPerSecond > 0 else { return }

        let delta = TimeInterval((value.location.x - session.anchorX) / pixelsPerSecond)
        if isLeading {
          state.updateClip(id: clip.id, sourceStart: session.anchorStart + delta)
        } else {
          state.updateClip(id: clip.id, sourceEnd: session.anchorEnd + delta)
        }
      }
      .onEnded { _ in
        state.endClipTrim()
        drag = nil
      }
  }

  // MARK: - Cut Tool

  private func seconds(at contentX: CGFloat) -> TimeInterval {
    geometry.seconds(at: contentX)
  }

  /// The scissors show only where a click would really cut: see `cutTime`, plus no
  /// drag in flight.
  private func isCutArmed(at location: CGPoint) -> Bool {
    guard drag == nil else { return false }
    return Self.cutTime(at: location, timelineWidth: timelineWidth, state: state) != nil
  }

  /// Where a plain click at `location` (strip coordinates) would cut, or nil when it
  /// would not: any tool but Cut, over a space, or within `TimelineClip.minDuration`
  /// of a piece's edge.
  ///
  /// Hover and click both ask this. The click must not depend on a hover event
  /// having armed the scissors first: macOS does not always deliver one (a click
  /// without moving after the window activates or after the previous cut).
  static func cutTime(at location: CGPoint, timelineWidth: CGFloat, state: VideoEditorState) -> TimeInterval? {
    guard state.timelineTool == .cut else { return nil }
    let geometry = Geometry(timelineWidth: timelineWidth, timelineDuration: CMTimeGetSeconds(state.timelineDuration))
    let time = geometry.seconds(at: location.x)
    return state.canSplit(atTimeline: time) ? time : nil
  }

  /// A plain click: under the Cut tool it splits where the scissors are; either way
  /// the playhead parks where you clicked — on a cut, right on the seam.
  private func handleClick(at contentX: CGFloat, wasArmed: Bool) {
    let time = seconds(at: contentX)
    if wasArmed, state.split(atTimeline: time) {
      cutHoverX = nil
    }
    state.seek(to: CMTime(seconds: time, preferredTimescale: 600))
  }

  /// Dashed chalk cut line with a scissors tag and the cut time. The tag flips to
  /// the left of the line near the end of the strip so it never clips.
  private func cutLine(at contentX: CGFloat) -> some View {
    let tagWidth: CGFloat = 82
    let flips = contentX + tagWidth + 8 > timelineWidth

    return ZStack(alignment: .topLeading) {
      Path { path in
        path.move(to: CGPoint(x: contentX, y: 0))
        path.addLine(to: CGPoint(x: contentX, y: trackHeight))
      }
      .stroke(EditorBrand.chalk, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))

      HStack(spacing: 5) {
        Image(systemName: "scissors")
          .font(.system(size: 10, weight: .semibold))
        Text(EditorBrand.clockTenths(seconds(at: contentX)))
          .font(EditorBrand.mono(10.5))
          .lineLimit(1)
      }
      .foregroundStyle(EditorBrand.chalk)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .fixedSize()
      .background(EditorBrand.surface, in: Capsule())
      .overlay(Capsule().strokeBorder(EditorBrand.hairline, lineWidth: 1))
      .offset(x: flips ? contentX - tagWidth - 6 : contentX + 6, y: 0)
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  // MARK: - Select / Reorder / Scrub

  /// One clip on the sequence — nothing to reorder, so drags scrub the playhead.
  private var isSingleClipSequence: Bool {
    state.placements.count <= 1
  }

  private func scrubTo(_ contentX: CGFloat) {
    let seconds = TimeInterval(contentX / max(pixelsPerSecond, 0.0001))
    state.scrub(to: CMTime(seconds: seconds, preferredTimescale: 600))
  }

  private func bodyGesture(_ placement: TimelineSequence.Placement) -> some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        if drag == nil {
          // Decided from the press itself, not from whether a hover event armed the
          // line beforehand.
          let armed = isCutArmed(at: value.startLocation)
          drag = DragSession(
            clipId: placement.clip.id,
            fromIndex: placement.index,
            wasCutArmed: armed,
            targetIndex: placement.index
          )
          cutHoverX = nil
          // Select on press, not on release, so activation is deterministic —
          // a click the system reports only as "ended" still selects the clip.
          if !armed { state.selectClip(id: placement.clip.id) }
        }
        guard var session = drag, session.clipId == placement.clip.id, !session.isTrimming else { return }
        // Under the Cut tool a press is a click: no reorder, no scrub.
        guard !session.wasCutArmed, !isCutTool else { return }

        session.translation = value.translation.width
        if session.isScrubbing {
          scrubTo(value.location.x)
        } else if !session.isReordering, abs(value.translation.width) > Self.reorderThreshold {
          if isSingleClipSequence {
            // Nothing to reorder yet: the drag scrubs the playhead instead.
            session.isScrubbing = true
            state.startScrubbing()
            scrubTo(value.location.x)
          } else {
            session.isReordering = true
            session.targetIndex = dropIndex(for: placement, translation: value.translation.width)
          }
        } else if session.isReordering {
          session.targetIndex = dropIndex(for: placement, translation: value.translation.width)
        }
        drag = session
      }
      .onEnded { value in
        defer { drag = nil }
        // A release-only click is judged against the tool before anything changes.
        let releaseArmed = drag == nil && isCutArmed(at: value.location)

        guard let session = drag, session.clipId == placement.clip.id, !session.isTrimming else {
          // No session means this was a plain click that only produced `onEnded`.
          guard drag == nil else { return }
          if !releaseArmed { state.selectClip(id: placement.clip.id) }
          handleClick(at: value.location.x, wasArmed: releaseArmed)
          return
        }

        if session.isScrubbing {
          state.endScrubbing()
        } else if session.isReordering {
          state.moveClip(id: placement.clip.id, toIndex: session.targetIndex)
        } else {
          // A plain click cuts under the Cut tool, else parks the playhead.
          if !session.wasCutArmed { state.selectClip(id: placement.clip.id) }
          handleClick(at: value.location.x, wasArmed: session.wasCutArmed)
        }
      }
  }

  /// Index the dragged clip lands on: whichever clip currently contains the dragged
  /// block's centre.
  private func dropIndex(for placement: TimelineSequence.Placement, translation: CGFloat) -> Int {
    let centre = x(for: placement.start) + (x(for: placement.end) - x(for: placement.start)) / 2
    let moved = centre + translation
    let seconds = TimeInterval(moved / max(pixelsPerSecond, 0.0001))

    if let hit = state.placement(atSequence: seconds) {
      return hit.index
    }
    if let gap = state.gap(atTimeline: seconds) {
      return gap.nextIndex > placement.index ? max(0, gap.nextIndex - 1) : gap.nextIndex
    }
    return translation < 0 ? 0 : max(0, state.clips.count - 1)
  }

  // MARK: - Context Menu

  @ViewBuilder
  private func contextMenu(_ placement: TimelineSequence.Placement) -> some View {
    Button {
      state.selectClip(id: placement.clip.id)
      state.splitAtPlayhead()
    } label: {
      Label(L10n.VideoEditor.cutAtPlayhead, systemImage: "scissors")
    }
    .keyboardShortcut("s", modifiers: [])
    .disabled(!state.canSplitAtPlayhead)

    Button(role: .destructive) {
      state.removeClip(id: placement.clip.id)
    } label: {
      Label(L10n.VideoEditor.deletePiece, systemImage: "trash")
    }
    .keyboardShortcut(.delete, modifiers: [])
    .disabled(state.clips.count <= 1)

    if state.hasGaps {
      Button {
        state.removeAllGaps()
      } label: {
        Label(L10n.VideoEditor.removeAllSpace, systemImage: "arrow.left.and.right.square")
      }
    }

    Divider()

    Button {
      state.deleteBeforePlayhead()
    } label: {
      Label(L10n.VideoEditor.deleteBeforePlayhead, systemImage: "arrow.left.to.line")
    }
    .disabled(!state.canDeleteBeforePlayhead)

    Button {
      state.deleteAfterPlayhead()
    } label: {
      Label(L10n.VideoEditor.deleteAfterPlayhead, systemImage: "arrow.right.to.line")
    }
    .disabled(!state.canDeleteAfterPlayhead)

    Button {
      state.moveClip(id: placement.clip.id, by: -1)
    } label: {
      Label(L10n.VideoEditor.moveClipLeft, systemImage: "arrow.left")
    }
    .disabled(placement.index == 0)

    Button {
      state.moveClip(id: placement.clip.id, by: 1)
    } label: {
      Label(L10n.VideoEditor.moveClipRight, systemImage: "arrow.right")
    }
    .disabled(placement.index >= state.clips.count - 1)
  }

  private func tooltip(for clip: TimelineClip) -> String {
    "\(name(of: clip))\n\(L10n.VideoEditor.clipCutHint)"
  }
}

// MARK: - Hatch

/// Diagonal stripes (135°) filling the rect: the space between pieces.
struct HatchPattern: Shape {
  var spacing: CGFloat
  var lineWidth: CGFloat

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let span = rect.width + rect.height
    var offset: CGFloat = -rect.height
    while offset < span {
      // A band from bottom-left to top-right, `lineWidth` wide along x.
      path.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.minX + offset + rect.height + lineWidth, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.minX + offset + lineWidth, y: rect.maxY))
      path.closeSubpath()
      offset += spacing
    }
    return path
  }
}
