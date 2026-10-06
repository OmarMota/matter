//
//  VideoEditorClipStripView.swift
//  Matter
//
//  The timeline's content lane: one rounded block per clip in the sequence, laid
//  shoulder to shoulder. Replaces the old continuous filmstrip with hatched cut
//  regions punched into it — clips are now real objects you can select, drag to
//  reorder, trim from either edge, and delete.
//
//  Hovering a clip arms the scissors: a chalk cut line with the cut time follows the
//  pointer, and a click splits the clip there. Option-click (or a click over trim
//  handles, trimmed-out footage, or a clip edge) selects and seeks as before; drags
//  still reorder or scrub, and the ruler above always scrubs.
//
//  A cut only splits. Once there are pieces, the selected one carries a small delete
//  chip (also ⌫ and the context menu), and the context menu can drop everything
//  before or after the playhead in one go.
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

  /// Visual separation between neighbouring clips. Purely cosmetic — the blocks still
  /// occupy their exact time spans, the gap is taken out of each block's width.
  fileprivate static let clipGap: CGFloat = 3
  private static let handleWidth: CGFloat = 12
  /// Extra trim-handle reach, extending inward into the clip. Never extends
  /// outward past the edge, where it would swallow clicks meant for the
  /// neighbouring clip across a cut.
  private static let handleReach: CGFloat = 10
  /// Pointer travel before a press turns from "select" into "reorder".
  private static let reorderThreshold: CGFloat = 6
  private static let coordinateSpace = "VideoEditorClipStrip"

  @State private var drag: DragSession?
  /// Pointer x while the scissors are armed; nil hides the cut line.
  @State private var cutHoverX: CGFloat?

  /// Brand chalk for the cut line, on black.
  private static let chalk = Color(red: 0.957, green: 0.973, blue: 0.914)
  /// Hard-edged delete chip on the selected piece.
  static let deleteChipSize: CGFloat = 16
  private static let deleteChipInset: CGFloat = 4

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
    /// Set by an edge-handle trim drag so body gestures leave the session alone.
    var isTrimming = false
    /// Whether the scissors were showing when the press began.
    var wasCutArmed = false
    var targetIndex: Int
    /// In/out points as they stood when a trim drag began. Translation is cumulative,
    /// so it must be applied to a fixed anchor rather than to the live clip — which
    /// SwiftUI may have already re-rendered mid-gesture.
    var anchorStart: TimeInterval = 0
    var anchorEnd: TimeInterval = 0
    /// Pointer x in the strip's stable coordinate space when the trim drag began.
    /// Measured here rather than in the handle's own space: the handle repositions
    /// on every tick, so a local measurement would feed back into itself and jitter.
    var anchorX: CGFloat = 0
  }

  /// Time ↔ x on the strip, which spans the whole structural timeline.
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
      let width = max(6, x(for: placement.end) - x(for: placement.start) - VideoEditorClipStripView.clipGap)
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

  // MARK: - Body

  var body: some View {
    let _ = observation.revision
    return ZStack(alignment: .leading) {
      Color.black.opacity(0.2)

      if state.isExtractingFrames, state.frameThumbnails.isEmpty {
        loadingRow
      } else {
        ForEach(renderedPlacements) { placement in
          clipBlock(placement)
        }
      }
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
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
    HStack {
      Spacer()
      ProgressView().scaleEffect(0.8)
      Text(L10n.VideoEditorTimeline.extractingFrames)
        .font(.caption)
        .foregroundColor(.secondary)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Clip Block

  @ViewBuilder
  private func clipBlock(_ placement: TimelineSequence.Placement) -> some View {
    let clip = placement.clip
    let isSelected = state.selectedClipId == clip.id
    let isDragging = drag?.clipId == clip.id && drag?.isReordering == true

    let rawWidth = x(for: placement.end) - x(for: placement.start)
    let width = max(6, rawWidth - Self.clipGap)
    let offsetX = x(for: placement.start) + Self.clipGap / 2

    ZStack(alignment: .leading) {
      thumbnails(for: clip, blockWidth: width)

      inactiveClipChrome(clip, width: width)

      if !clip.isPrimary {
        insertedClipChrome(clip, width: width)
      }

      Radius.rect(Radius.tile)
        .strokeBorder(
          isSelected ? Color.yellow : Color.white.opacity(0.16),
          lineWidth: isSelected ? 2.5 : 1
        )
        .allowsHitTesting(false)
    }
    .frame(width: width, height: trackHeight)
    .clipShape(Radius.rect(Radius.tile))
    // The thumbnail cells are visual content only. Keep the entire clip block as
    // one reliable pointer target, including cells whose image has transparent
    // or empty areas.
    .contentShape(Rectangle())
    .overlay(alignment: .leading) {
      if isSelected {
        trimHandle(clip: clip, isLeading: true)
          .offset(x: Self.activeLeadingOffset(for: clip, width: width))
      }
    }
    .overlay(alignment: .trailing) {
      if isSelected {
        trimHandle(clip: clip, isLeading: false)
          .offset(x: -(width - Self.activeTrailingOffset(for: clip, width: width)))
      }
    }
    .overlay(alignment: .topLeading) {
      if isSelected, let chipX = Self.deleteChipX(for: clip, width: width, clipCount: state.clips.count) {
        deleteChip(clip: clip)
          .offset(x: chipX, y: Self.deleteChipInset)
      }
    }
    .shadow(color: .black.opacity(isDragging ? 0.5 : 0), radius: isDragging ? 8 : 0)
    .opacity(isDragging ? 0.85 : 1)
    .offset(x: offsetX + (isDragging ? (drag?.translation ?? 0) : 0))
    .zIndex(isDragging ? 2 : (isSelected ? 1 : 0))
    .gesture(bodyGesture(placement))
    .contextMenu { contextMenu(placement) }
    .accessibilityIdentifier("video-editor.clip-item.\(clip.id.uuidString)")
    .help(tooltip(for: clip))
  }

  /// Tint + filename so an inserted video reads differently from the recording.
  private func insertedClipChrome(_ clip: TimelineClip, width: CGFloat) -> some View {
    ZStack(alignment: .bottomLeading) {
      Color(red: 0.35, green: 0.65, blue: 0.95).opacity(0.18)

      if width > 54 {
        Text(clip.url?.lastPathComponent ?? "")
          .font(.system(size: 9, weight: .medium))
          .foregroundColor(.white.opacity(0.9))
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.horizontal, 4)
          .padding(.vertical, 2)
          .background(.black.opacity(0.45), in: Radius.rect(Radius.ornament))
          .padding(4)
      }
    }
    .allowsHitTesting(false)
  }

  /// Dim the portions outside the active in/out points while preserving their
  /// original slot. This makes re-extension visible without moving neighbours.
  @ViewBuilder
  private func inactiveClipChrome(_ clip: TimelineClip, width: CGFloat) -> some View {
    if clip.slotDuration > 0 {
      let leadingWidth = width * CGFloat(max(0, clip.sourceStart - clip.slotStart) / clip.slotDuration)
      let trailingWidth = width * CGFloat(max(0, clip.slotEnd - clip.sourceEnd) / clip.slotDuration)

      ZStack(alignment: .leading) {
        if leadingWidth > 0.5 {
          LinearGradient(
            colors: [Color.black.opacity(0.66), Color.black.opacity(0.42)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
          .frame(width: leadingWidth, height: trackHeight)
        }

        if trailingWidth > 0.5 {
          LinearGradient(
            colors: [Color.black.opacity(0.42), Color.black.opacity(0.66)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
          .frame(width: trailingWidth, height: trackHeight)
          .offset(x: width - trailingWidth)
        }
      }
      .frame(width: width, height: trackHeight, alignment: .leading)
      .allowsHitTesting(false)
    } else {
      EmptyView()
    }
  }

  private static func activeLeadingOffset(for clip: TimelineClip, width: CGFloat) -> CGFloat {
    guard clip.slotDuration > 0 else { return 0 }
    return width * CGFloat(max(0, clip.sourceStart - clip.slotStart) / clip.slotDuration)
  }

  private static func activeTrailingOffset(for clip: TimelineClip, width: CGFloat) -> CGFloat {
    guard clip.slotDuration > 0 else { return width }
    return width * CGFloat(max(0, clip.sourceEnd - clip.slotStart) / clip.slotDuration)
  }

  // MARK: - Thumbnails

  /// Frames for a clip's source window.
  ///
  /// The full source strip is laid out at the clip's slot scale and then shifted left
  /// by the slot start, so each frame stays under the moment it belongs to no matter
  /// how the active range is trimmed.
  @ViewBuilder
  private func thumbnails(for clip: TimelineClip, blockWidth: CGFloat) -> some View {
    let images = images(for: clip)

    if images.isEmpty {
      LinearGradient(
        colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
        startPoint: .top,
        endPoint: .bottom
      )
    } else {
      let scale = clip.slotDuration > 0 ? blockWidth / CGFloat(clip.slotDuration) : 0
      let fullWidth = max(blockWidth, scale * CGFloat(clip.sourceDuration))
      let cellWidth = fullWidth / CGFloat(images.count)

      let sourceOffset = scale * CGFloat(clip.slotStart)
      let placementStart = state.placements.first(where: { $0.clip.id == clip.id }).map { x(for: $0.start) + Self.clipGap / 2 } ?? 0
      let localLower = max(0, (visibleRange?.lowerBound ?? placementStart) - placementStart)
      let localUpper = min(blockWidth, (visibleRange?.upperBound ?? (placementStart + blockWidth)) - placementStart)
      let first = max(0, min(images.count, Int(floor((sourceOffset + localLower) / max(CGFloat.leastNonzeroMagnitude, cellWidth)))))
      let last = max(first, min(images.count, Int(ceil((sourceOffset + max(localLower, localUpper)) / max(CGFloat.leastNonzeroMagnitude, cellWidth)))))
      HStack(spacing: 0) {
        Color.clear.frame(width: CGFloat(first) * cellWidth)
        ForEach(first..<last, id: \.self) { index in
          Image(nsImage: images[index])
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: cellWidth, height: trackHeight)
        }
      }
      .frame(width: fullWidth, alignment: .leading)
      .offset(x: -scale * CGFloat(clip.slotStart))
      .frame(width: blockWidth, alignment: .leading)
      .clipped()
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

  /// Yellow chevron handles matching the editor's original trim affordance. Dragging
  /// one moves the clip's in/out point within its own source asset, so material
  /// trimmed away earlier comes back when you pull outward.
  ///
  /// The grab area extends inward into the clip. The old symmetric bleed reached
  /// 6 px outward, swallowing clicks meant for the neighbouring clip.
  private func trimHandle(clip: TimelineClip, isLeading: Bool) -> some View {
    let visual = Radius.rect(Radius.ornament)
      .fill(Color.yellow)
      .frame(width: Self.handleWidth, height: trackHeight)
      .overlay(
        Image(systemName: isLeading ? "chevron.compact.left" : "chevron.compact.right")
          .font(.system(size: 15, weight: .bold))
          .foregroundColor(.black.opacity(0.55))
      )

    return HStack(spacing: 0) {
      if isLeading {
        visual
        Color.clear.frame(width: Self.handleReach)
      } else {
        Color.clear.frame(width: Self.handleReach)
        visual
      }
    }
    .frame(height: trackHeight)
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
    // The named space is the strip itself, which never moves — the handle does
    // (its offset tracks the active edge on every tick), and measuring there
    // would make the drag's own output corrupt its input.
    DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        if drag == nil {
          state.beginClipTrim(id: clip.id)
          drag = DragSession(
            clipId: clip.id,
            fromIndex: 0,
            isTrimming: true,
            targetIndex: 0,
            anchorStart: clip.sourceStart,
            anchorEnd: clip.sourceEnd,
            anchorX: value.location.x
          )
        }
        guard let session = drag, session.clipId == clip.id, session.isTrimming, pixelsPerSecond > 0 else { return }

        let delta = TimeInterval((value.location.x - session.anchorX) / pixelsPerSecond)
        if isLeading {
          state.updateClip(id: clip.id, sourceStart: session.anchorStart + delta)
        } else {
          state.updateClip(id: clip.id, sourceEnd: session.anchorEnd + delta)
        }
        drag = session
      }
      .onEnded { _ in
        state.endClipTrim()
        drag = nil
      }
  }

  // MARK: - Delete Chip

  /// Small hard-edged × on the selected piece, so a cut is one click away from a
  /// shorter video. Shown only once there is more than one piece (the last one can
  /// never be deleted) and only where it fits clear of both trim handles.
  private func deleteChip(clip: TimelineClip) -> some View {
    Button {
      state.removeClip(id: clip.id)
    } label: {
      Image(systemName: "xmark")
        .font(.system(size: 8, weight: .bold))
        .foregroundColor(Self.chalk)
        .frame(width: Self.deleteChipSize, height: Self.deleteChipSize)
        .background(Color.black)
        .overlay(Rectangle().strokeBorder(Self.chalk.opacity(0.5), lineWidth: 1))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(L10n.VideoEditor.deleteClipHint)
    .accessibilityLabel(L10n.VideoEditor.removeClip)
    .accessibilityIdentifier("video-editor.clip-delete.\(clip.id.uuidString)")
  }

  /// Chip x inside its block: just inside the trailing trim handle's reach, or nil
  /// when the piece is too narrow to hold it beside both handles.
  static func deleteChipX(for clip: TimelineClip, width: CGFloat, clipCount: Int) -> CGFloat? {
    guard clipCount > 1 else { return nil }
    let reach = handleWidth + handleReach
    let leading = activeLeadingOffset(for: clip, width: width)
    let trailing = activeTrailingOffset(for: clip, width: width)
    let x = trailing - reach - deleteChipInset - deleteChipSize
    guard x >= leading + reach + deleteChipInset else { return nil }
    return x
  }

  // MARK: - Scissors

  private func seconds(at contentX: CGFloat) -> TimeInterval {
    geometry.seconds(at: contentX)
  }

  /// The scissors show only where a click would really cut: see `cutTime`, plus no
  /// drag in flight and Option not held.
  private func isCutArmed(at location: CGPoint) -> Bool {
    guard drag == nil, !NSEvent.modifierFlags.contains(.option) else { return false }
    return Self.cutTime(at: location, timelineWidth: timelineWidth, state: state) != nil
  }

  /// Where a plain click at `location` (strip coordinates) would cut, or nil when it
  /// would only select and seek: over trimmed-out footage, within
  /// `TimelineClip.minDuration` of a clip edge, or on the selected piece's trim
  /// handles or delete chip.
  ///
  /// Hover and click both ask this, against the selection as it stood before the
  /// press. The click must not depend on a hover event having armed the scissors
  /// first: macOS does not always deliver one (a click without moving after the
  /// window activates or after the previous cut), and the click then only seeked.
  static func cutTime(at location: CGPoint, timelineWidth: CGFloat, state: VideoEditorState) -> TimeInterval? {
    let geometry = Geometry(timelineWidth: timelineWidth, timelineDuration: CMTimeGetSeconds(state.timelineDuration))
    guard !isOverSelectedClipControls(location, geometry: geometry, state: state) else { return nil }
    let time = geometry.seconds(at: location.x)
    return state.canSplit(atTimeline: time) ? time : nil
  }

  /// Mirrors the selected piece's overlays: trim handles reaching
  /// `handleWidth + handleReach` inward from each active edge, and the delete chip.
  private static func isOverSelectedClipControls(
    _ location: CGPoint,
    geometry: Geometry,
    state: VideoEditorState
  ) -> Bool {
    guard let id = state.selectedClipId,
          let placement = state.placements.first(where: { $0.clip.id == id })
    else { return false }

    let block = geometry.block(for: placement)
    let reach = handleWidth + handleReach
    let leadingEdge = block.start + activeLeadingOffset(for: placement.clip, width: block.width)
    let trailingEdge = block.start + activeTrailingOffset(for: placement.clip, width: block.width)
    if (leadingEdge ... leadingEdge + reach).contains(location.x)
      || (trailingEdge - reach ... trailingEdge).contains(location.x) {
      return true
    }

    guard let chipX = deleteChipX(for: placement.clip, width: block.width, clipCount: state.clips.count) else {
      return false
    }
    let chip = CGRect(
      x: block.start + chipX,
      y: deleteChipInset,
      width: deleteChipSize,
      height: deleteChipSize
    ).insetBy(dx: -2, dy: -2)
    return chip.contains(location)
  }

  /// A plain click: cut where the scissors are, otherwise select-and-seek. The armed
  /// state is decided at the press, before the press selects anything, so the trim
  /// handles that appear on a newly selected clip cannot swallow the cut.
  private func handleClick(at contentX: CGFloat, wasArmed: Bool) {
    let time = seconds(at: contentX)
    if wasArmed, !NSEvent.modifierFlags.contains(.option), state.split(atTimeline: time) {
      cutHoverX = nil
    }
    // Either way the playhead parks where you clicked — on a cut, right on the seam.
    state.seek(to: CMTime(seconds: time, preferredTimescale: 600))
  }

  /// Hard-edged chalk cut line with a scissors tag and the cut time. The tag flips to
  /// the left of the line near the end of the strip so it never clips.
  private func cutLine(at contentX: CGFloat) -> some View {
    let tagWidth: CGFloat = 74
    let flips = contentX + tagWidth + 2 > timelineWidth

    return ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(Self.chalk)
        .frame(width: 1.5, height: trackHeight)
        .shadow(color: .black.opacity(0.8), radius: 0, x: 1)
        .offset(x: contentX - 0.75)

      HStack(spacing: 4) {
        Image(systemName: "scissors")
          .font(.system(size: 10, weight: .semibold))
        Text(Self.cutTimeLabel(seconds(at: contentX)))
          .font(.system(size: 10, weight: .medium, design: .monospaced))
          .lineLimit(1)
      }
      .foregroundColor(Self.chalk)
      .padding(.horizontal, 5)
      .padding(.vertical, 3)
      .frame(width: tagWidth, alignment: .leading)
      .background(Color.black)
      .overlay(Rectangle().strokeBorder(Self.chalk.opacity(0.35), lineWidth: 1))
      .offset(x: flips ? contentX - tagWidth - 1 : contentX + 1, y: 0)
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  /// `mm:ss.t` — a tenth of a second is about the precision a pointer cut can hit.
  private static func cutTimeLabel(_ seconds: TimeInterval) -> String {
    let tenths = Int((max(0, seconds) * 10).rounded(.down))
    let whole = tenths / 10
    return String(format: "%02d:%02d.%d", whole / 60, whole % 60, tenths % 10)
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
          state.selectClip(id: placement.clip.id)
        }
        guard var session = drag, session.clipId == placement.clip.id, !session.isTrimming else { return }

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
        // A release-only click is judged against the selection before it changes.
        let releaseArmed = drag == nil && isCutArmed(at: value.location)
        // A click on macOS can finish a zero-distance drag without giving the
        // gesture an `onChanged` callback. Selection must therefore also happen
        // on release; otherwise the click still seeks but leaves the old clip's
        // trim handles visible.
        state.selectClip(id: placement.clip.id)

        guard let session = drag, session.clipId == placement.clip.id, !session.isTrimming else {
          // No session means this was a plain click that only produced `onEnded`.
          guard drag == nil else { return }
          handleClick(at: value.location.x, wasArmed: releaseArmed)
          return
        }

        if session.isScrubbing {
          state.endScrubbing()
        } else if session.isReordering {
          state.moveClip(id: placement.clip.id, toIndex: session.targetIndex)
        } else {
          // A plain click cuts under armed scissors, else parks the playhead.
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

    guard let hit = state.placement(atSequence: seconds) else {
      return translation < 0 ? 0 : max(0, state.clips.count - 1)
    }
    return hit.index
  }

  // MARK: - Context Menu

  @ViewBuilder
  private func contextMenu(_ placement: TimelineSequence.Placement) -> some View {
    Button {
      state.selectClip(id: placement.clip.id)
      state.splitAtPlayhead()
    } label: {
      Label(L10n.VideoEditor.splitAtPlayhead, systemImage: "scissors")
    }
    .disabled(!state.canSplitAtPlayhead)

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

    Divider()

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

    Divider()

    Button(role: .destructive) {
      state.removeClip(id: placement.clip.id)
    } label: {
      Label(L10n.VideoEditor.removeClip, systemImage: "trash")
    }
    .disabled(state.clips.count <= 1)
  }

  private func tooltip(for clip: TimelineClip) -> String {
    let name = clip.url?.lastPathComponent ?? L10n.VideoEditor.clipPrimaryLabel
    return "\(name)\n\(L10n.VideoEditor.clipCutHint)"
  }
}
