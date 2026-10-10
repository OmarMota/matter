//
//  VideoEditorSoundLaneView.swift
//  Matter
//
//  The Sounds and Music lanes of a video project. Each sound effect is a small
//  block at the moment it plays (an icon for its kind, its name when there is
//  room), the music a long block with its waveform. Same chips as the zoom and
//  speed lanes: one flat fill, a hairline, orange when selected.
//
//  Click a sound to select it (⌘-click adds or removes one, ⇧-click takes every
//  sound between it and the last one clicked, ⌘A all, Esc none, or drag a
//  marquee from empty space); the selection's actions float just above it
//  (volume, mute, Replace, Edit, Delete). Click empty space to add a sound
//  there from the library. Double-click a sound for its inspector, drag its
//  volume line up or down, drag it anywhere else to move it — with the rest of
//  the selection — in time: the picture follows the sound grabbed, so it can be
//  lined up with its frame. It snaps to the playhead, the cuts and the other
//  sounds (a dashed guide), else to 1/60 s; ⌘ drags freely, ⌥ drops copies and
//  leaves the originals. ⌘D duplicates, ⌘C / ⌘V copy and paste at the playhead,
//  ← / → move the selection a frame (⇧ ten). Right-click for the quick actions
//  and to add audio. Blocks are drawn in one Canvas, so a project with
//  hundreds of key presses stays light.
//
//  Time → x is `VideoTimelineView.x(for:)`, the playhead's and the video
//  strip's own mapping; a block's left edge and its 1 pt start marker sit
//  exactly on the sound's start.
//

import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct VideoEditorSoundLaneView: View {
  enum Content: Equatable {
    /// One effect track.
    case effects(track: String)
    case music

    var trackID: String {
      switch self {
      case .effects(let track): track
      case .music: VideoEditorSoundTrack.musicID
      }
    }
  }

  let state: VideoEditorState
  let content: Content
  let timelineWidth: CGFloat
  let height: CGFloat
  let visibleRange: ClosedRange<CGFloat>?
  /// Where this lane sits in the timeline, and which effect track is under a
  /// y of the timeline: a drag moves sounds up or down tracks.
  let laneY: CGFloat
  let trackAt: (CGFloat) -> String?
  @StateObject private var observation: VideoEditorTimelineObservation
  @ObservedObject private var waveforms: VideoEditorWaveformCache

  /// A drag on a block's volume line: the clips it changes and where it began.
  @State private var volumeDrag: (ids: Set<String>, startVolume: Double, startY: CGFloat, height: CGFloat)?
  /// The sound grabbed by a move: where it started and where it was taken.
  @State private var dragGrab: (id: String, origin: TimeInterval, grabOffset: TimeInterval)?
  @State private var hoverLocation: CGPoint?
  /// A marquee from empty lane space: where it started and where it is now.
  @State private var marquee: (from: CGFloat, to: CGFloat)?

  /// Drags land on 1/60 s unless ⌥ is held.
  static let snapRate: Double = 60

  /// How close (points) a dragged edge must come to a target to snap.
  private static let snapDistance: CGFloat = 8

  /// Narrowest a block is drawn, so a 30 ms click can still be grabbed.
  private static let minBlockWidth: CGFloat = 12
  private static let labelMinWidth: CGFloat = 44
  private static let blockInset: CGFloat = 3

  init(
    state: VideoEditorState,
    content: Content,
    timelineWidth: CGFloat,
    height: CGFloat,
    visibleRange: ClosedRange<CGFloat>?,
    laneY: CGFloat = 0,
    trackAt: @escaping (CGFloat) -> String? = { _ in nil }
  ) {
    self.state = state
    self.content = content
    self.timelineWidth = timelineWidth
    self.height = height
    self.visibleRange = visibleRange
    self.laneY = laneY
    self.trackAt = trackAt
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .sounds))
    _waveforms = ObservedObject(wrappedValue: state.waveformCache)
  }

  private struct Block: Identifiable {
    let clip: VideoEditorSoundClip
    let rect: CGRect
    /// A copy an ⌥-drag will drop: drawn, never hit.
    var isGhost = false
    var id: String { isGhost ? "ghost-" + clip.id : clip.id }
  }

  var body: some View {
    let _ = observation.revision
    let blocks = layoutBlocks()

    ZStack(alignment: .topLeading) {
      TimelineTrackLaneWell()

      Canvas { context, size in
        draw(blocks, in: &context, size: size)
      }
      .allowsHitTesting(false)

      // An empty lane says what a click does.
      if laneClips.isEmpty, state.project != nil {
        Label(
          content == .music ? L10n.VideoProject.musicLanePlaceholder : L10n.VideoProject.soundsLanePlaceholder,
          systemImage: "plus"
        )
        .font(EditorBrand.mono(10))
        .foregroundStyle(EditorBrand.ink40)
        .padding(.horizontal, 8)
        .frame(height: height)
        .offset(x: max(0, (visibleRange?.lowerBound ?? 0)))
        .allowsHitTesting(false)
      }

      // Over empty space: a ghost of what a click adds, at the pointer.
      if let hover = hoverLocation, marquee == nil, dragGrab == nil, state.project != nil,
         hit(blocks, atX: hover.x) == nil, !state.hasSoundSelection {
        Text("+ " + (content == .music ? L10n.VideoProject.musicCaption : L10n.VideoProject.soundCaption))
          .font(EditorBrand.mono(9.5))
          .foregroundStyle(EditorBrand.chalk)
          .padding(.horizontal, 5)
          .frame(height: height - Self.blockInset * 2)
          .overlay(Rectangle().strokeBorder(EditorBrand.ink(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
          .offset(x: min(hover.x, timelineWidth - 70), y: Self.blockInset)
          .allowsHitTesting(false)
      }

      if let marquee {
        Rectangle()
          .fill(EditorBrand.selection.opacity(0.12))
          .overlay(Rectangle().strokeBorder(EditorBrand.selection, lineWidth: 1))
          .frame(width: abs(marquee.to - marquee.from), height: height)
          .offset(x: min(marquee.from, marquee.to))
          .allowsHitTesting(false)
      }


      if let id = state.inspectedSoundId, let block = blocks.first(where: { $0.id == id }) {
        TimelineSegmentPopoverAnchor(
          layout: TimelineSegmentPopoverAnchorLayout(
            leading: block.rect.minX,
            segmentWidth: block.rect.width,
            trackWidth: timelineWidth
          ),
          height: height,
          isPresented: inspectorBinding(for: id),
          arrowEdge: .top
        ) {
          Color.clear.allowsHitTesting(false)
        } popoverContent: {
          VideoEditorSoundInspector(state: state, soundId: id) {
            state.inspectedSoundId = nil
          }
        }
      }
    }
    .frame(width: timelineWidth, height: height)
    .contentShape(Rectangle())
    .highPriorityGesture(dragGesture(blocks))
    // Double-click opens the inspector; a click selects (⇧/⌘ adds to the
    // selection) and its volume is in the Sounds bar above the timeline.
    .onTapGesture(count: 2) { location in
      if let block = hit(blocks, atX: location.x) {
        state.selectSound(id: block.id)
        state.inspectedSoundId = block.id
      }
    }
    .onTapGesture { location in
      let modifiers = NSEvent.modifierFlags
      if let block = hit(blocks, atX: location.x) {
        if modifiers.contains(.shift) {
          state.selectSoundRange(to: block.id)
        } else {
          state.selectSound(id: block.id, extending: modifiers.contains(.command))
        }
      } else if state.hasSoundSelection || state.inspectedSoundId != nil {
        // The first click on empty space drops the selection…
        state.selectSound(id: nil)
        state.inspectedSoundId = nil
      } else if state.project != nil {
        // …and on an empty row it adds a sound right there.
        switch content {
        case .effects(let track): state.soundLibraryRequest = .add(atSequence: time(atX: location.x), track: track)
        case .music: presentAddPanel()
        }
      }
    }
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        hoverLocation = location
        if let block = hit(blocks, atX: location.x) {
          let onVolume = abs(location.y - Self.volumeY(block.clip.volume, in: block.rect)) <= 4
          (onVolume ? NSCursor.resizeUpDown : NSCursor.openHand).set()
        } else {
          NSCursor.arrow.set()
        }
      case .ended:
        hoverLocation = nil
        NSCursor.arrow.set()
      }
    }
    .contextMenu { contextMenu(blocks) }
    .help(content == .music ? L10n.VideoProject.musicLaneHint : L10n.VideoProject.soundsLaneHint)
    .onAppear { loadWaveforms() }
    .onChange(of: observation.revision) { loadWaveforms() }
  }

  // MARK: - Layout

  private var axisSeconds: TimeInterval {
    max(0.0001, CMTimeGetSeconds(state.timelineDuration))
  }

  private func x(for time: TimeInterval) -> CGFloat {
    VideoTimelineView.x(for: time, timelineWidth: timelineWidth, state: state)
  }

  private func time(atX x: CGFloat) -> TimeInterval {
    CMTimeGetSeconds(VideoTimelineView.time(atX: x, timelineWidth: timelineWidth, state: state))
  }

  private var laneClips: [VideoEditorSoundClip] {
    content == .music ? state.musicSounds : state.effectSounds.filter { $0.trackID == content.trackID }
  }

  /// Every sound this lane may draw: its own, plus effect sounds a drag is
  /// carrying onto it from another track.
  private var candidateClips: [VideoEditorSoundClip] {
    content == .music ? state.musicSounds : state.effectSounds
  }

  private func layoutBlocks() -> [Block] {
    let range = visibleRange ?? (0 ... timelineWidth)
    let preview = state.soundDragPreview
    func block(_ clip: VideoEditorSoundClip, span: ClosedRange<TimeInterval>, ghost: Bool) -> Block? {
      let startX = x(for: span.lowerBound)
      let width = max(Self.minBlockWidth, x(for: span.upperBound) - startX)
      guard startX + width >= range.lowerBound - Self.minBlockWidth,
            startX <= range.upperBound + Self.minBlockWidth
      else { return nil }
      return Block(
        clip: clip,
        rect: CGRect(x: startX, y: Self.blockInset, width: width, height: height - Self.blockInset * 2),
        isGhost: ghost
      )
    }
    var blocks: [Block] = []
    let here = content.trackID
    for clip in candidateClips {
      guard let span = state.soundSequenceRange(for: clip) else { continue }
      guard let preview, preview.ids.contains(clip.id) else {
        if clip.trackID == here, let b = block(clip, span: span, ghost: false) { blocks.append(b) }
        continue
      }
      let moved = span.lowerBound + preview.delta ... span.upperBound + preview.delta
      let landing = preview.trackShift == 0 ? clip.trackID : state.shiftedTrack(of: clip, by: preview.trackShift)
      // ⌥: the originals stay and a ghost shows where the copy lands.
      if preview.duplicate, clip.trackID == here, let b = block(clip, span: span, ghost: false) { blocks.append(b) }
      if landing == here, let b = block(clip, span: moved, ghost: preview.duplicate) { blocks.append(b) }
    }
    return blocks.sorted { $0.rect.minX < $1.rect.minX }
  }

  /// The block under x: the selected one first, then the one starting nearest.
  private func hit(_ blocks: [Block], atX x: CGFloat) -> Block? {
    let candidates = blocks.filter { !$0.isGhost && x >= $0.rect.minX - 2 && x <= $0.rect.maxX + 2 }
    if let selected = candidates.first(where: { state.isSoundSelected($0.id) }) { return selected }
    return candidates.min { abs($0.rect.minX - x) < abs($1.rect.minX - x) }
  }

  // MARK: - Drawing

  private func draw(_ blocks: [Block], in context: inout GraphicsContext, size: CGSize) {
    for (index, block) in blocks.enumerated() {
      let clip = block.clip
      let isSelected = state.isSoundSelected(clip.id)
      let preview = state.soundDragPreview
      let isDragging = preview?.ids.contains(clip.id) == true && !(preview?.duplicate == true && !block.isGhost)
      let rect = block.rect
      let path = Path(rect)
      if block.isGhost {
        context.fill(path, with: .color(EditorBrand.selection.opacity(0.18)))
        context.stroke(
          Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(EditorBrand.selection),
          style: StrokeStyle(lineWidth: 1, dash: [3, 2])
        )
        continue
      }
      let fill = clip.isMuted ? 0.03 : (clip.effect == nil ? 0.08 : 0.13)
      // Selected: a flat orange block, its marks in dark ink.
      context.fill(path, with: .color(isSelected ? EditorBrand.selection.opacity(clip.isMuted ? 0.45 : 1) : EditorBrand.ink(fill)))
      if isDragging {
        context.fill(path, with: .color(Color.black.opacity(0.14)))
      }

      // The music bed's own waveform, under its label, and the ducking line over it.
      // Music and recorded takes show their waveform.
      if content == .music || clip.take != nil, let url = musicWaveformURL(clip), let peaks = waveforms.peaks(for: url), !peaks.isEmpty {
        drawWaveform(peaks, clip: clip, in: rect, selected: isSelected, context: &context)
      }
      if content == .music, clip.ducking.isEnabled {
        drawDucking(clip, in: rect, context: &context)
      }

      let border = isSelected ? EditorBrand.selection : EditorBrand.ink(clip.isMuted ? 0.18 : 0.35)
      context.stroke(
        Path(rect.insetBy(dx: isSelected ? 0.75 : 0.5, dy: isSelected ? 0.75 : 0.5)),
        with: .color(border),
        style: StrokeStyle(lineWidth: isSelected ? 1.5 : 1, dash: clip.isMuted ? [3, 2] : [])
      )
      // The exact start, where the sound hits: 1 pt centred on the time, the
      // lane's full height, like the playhead's line.
      context.fill(
        Path(CGRect(x: rect.minX - 0.5, y: 0, width: 1, height: size.height)),
        with: .color(isSelected ? EditorBrand.selection : EditorBrand.ink(0.75))
      )

      // The volume line: 0 at the bottom, as recorded (0 dB) in the middle,
      // +6 dB at the top. Drag it up or down.
      let volumeY = Self.volumeY(clip.volume, in: rect)
      context.fill(
        Path(CGRect(x: rect.minX + 1, y: volumeY - 0.5, width: max(1, rect.width - 2), height: 1)),
        with: .color(isSelected ? EditorBrand.onSelection.opacity(0.8) : EditorBrand.ink(0.5))
      )
      if let drag = volumeDrag, drag.ids.contains(clip.id) {
        let label = context.resolve(
          Text(VideoEditorSoundClip.decibelLabel(for: clip.volume)).font(EditorBrand.mono(9)).foregroundColor(EditorBrand.chalk)
        )
        context.draw(label, at: CGPoint(x: rect.maxX + 4, y: max(6, volumeY - 7)), anchor: .leading)
      }

      // Room up to the next block decides what fits: icon, then name.
      let nextX = index + 1 < blocks.count ? blocks[index + 1].rect.minX : size.width
      let room = max(rect.width, min(nextX - rect.minX, 160)) - 4
      let ink = isSelected ? EditorBrand.onSelection : EditorBrand.ink(clip.isMuted ? 0.35 : 0.7)
      if room >= 12 {
        var icon = context.resolve(Image(systemName: Self.symbol(for: clip)))
        icon.shading = .color(ink)
        context.draw(icon, in: CGRect(x: rect.minX + 3, y: rect.midY - 5, width: 10, height: 10))
      }
      if room >= Self.labelMinWidth {
        var label = clip.name
        if clip.effect?.dspVariant != nil {
          label += " · " + VideoEditorSoundEffect.title(for: clip.effect?.variant ?? "")
        }
        if state.renderingSoundIDs.contains(clip.id) { label += " …" }
        let text = context.resolve(
          Text(label).font(EditorBrand.mono(9.5)).foregroundColor(ink)
        )
        context.draw(text, at: CGPoint(x: rect.minX + 16, y: rect.midY), anchor: .leading)
      }
    }
    // The take being recorded onto this track, growing with the playhead.
    if let session = state.recordingSession, session.track == content.trackID, session.playIndex != nil {
      let from = x(for: session.startSequence), to = max(from + 2, x(for: session.current))
      let rect = CGRect(x: from, y: Self.blockInset, width: to - from, height: size.height - Self.blockInset * 2)
      context.fill(Path(rect), with: .color(EditorBrand.selection.opacity(0.22)))
      context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(EditorBrand.selection), lineWidth: 1)
      if rect.width > 40 {
        let label = context.resolve(Text("● REC").font(EditorBrand.mono(9.5)).foregroundColor(EditorBrand.selection))
        context.draw(label, at: CGPoint(x: rect.minX + 6, y: rect.midY), anchor: .leading)
      }
    }
    // Where a drag snapped: a dashed guide through the lane.
    if let snapped = state.soundDragPreview?.snappedTime {
      let guideX = x(for: snapped)
      var guide = Path()
      guide.move(to: CGPoint(x: guideX, y: 0))
      guide.addLine(to: CGPoint(x: guideX, y: size.height))
      context.stroke(guide, with: .color(EditorBrand.selection), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }
  }

  private func drawWaveform(
    _ peaks: [Float],
    clip: VideoEditorSoundClip,
    in rect: CGRect,
    selected: Bool,
    context: inout GraphicsContext
  ) {
    let duration = max(0.001, state.soundDuration(for: clip))
    let secondsPerPoint = duration / Double(max(1, rect.width))
    var bars = Path()
    var x = rect.minX + 2
    while x < rect.maxX - 2 {
      let from = Double(x - rect.minX) * secondsPerPoint
      let peak = CGFloat(VideoEditorWaveformCache.peak(in: peaks, from: from, to: from + 3 * secondsPerPoint))
      let barHeight = max(1, peak * (rect.height - 6))
      bars.addRect(CGRect(x: x, y: rect.midY - barHeight / 2, width: 2, height: barHeight))
      x += 3
    }
    context.fill(bars, with: .color(selected ? EditorBrand.onSelection.opacity(0.35) : EditorBrand.ink(0.22)))
  }

  /// The music's volume over time, ducking only: full at the top of the block,
  /// fully ducked at the bottom.
  private func drawDucking(_ clip: VideoEditorSoundClip, in rect: CGRect, context: inout GraphicsContext) {
    let envelope = state.duckingEnvelope(for: clip)
    guard !envelope.isEmpty else { return }
    let low = clip.ducking.gain
    let map = state.sequenceMap
    let top = rect.minY + 3
    let depth = rect.height - 6
    var line = Path()
    let range = visibleRange ?? (0 ... timelineWidth)
    let firstX = max(rect.minX, range.lowerBound)
    let lastX = min(rect.maxX, range.upperBound)
    var x = firstX
    while x <= lastX {
      let output = map.toOutput(time(atX: x))
      let gain = VideoEditorDuckingPlanner.gain(at: output, in: envelope)
      let y = top + CGFloat((1 - gain) / max(0.0001, 1 - low)) * depth
      if x == firstX { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
      x += 1
    }
    context.stroke(line, with: .color(EditorBrand.ink(0.85)), lineWidth: 1)
  }

  private func musicWaveformURL(_ clip: VideoEditorSoundClip) -> URL? {
    state.soundFileURL(for: clip)
  }

  private func loadWaveforms() {
    for clip in laneClips where content == .music || clip.take != nil {
      if let url = musicWaveformURL(clip) { waveforms.ensureLoaded(for: url) }
    }
  }

  static func symbol(for clip: VideoEditorSoundClip) -> String {
    switch clip.kind {
    case "click", "tap", "press": "cursorarrow.click"
    case "key", "keys", "type", "typing", "keyboard": "keyboard"
    case "whoosh", "swipe", "swoosh", "slide": "wind"
    case "chime", "bell", "notify", "notification", "success": "bell"
    case "pop", "bubble": "circle"
    case "music": "music.note"
    case "scroll": "scroll"
    case "error", "fail": "exclamationmark.triangle"
    default: "waveform"
    }
  }

  // MARK: - Volume line

  /// Linear volume 0…2 on the block's height (1 = the middle).
  static func volumeY(_ volume: Double, in rect: CGRect) -> CGFloat {
    let usable = rect.height - 6
    return rect.maxY - 3 - CGFloat(min(2, max(0, volume)) / 2) * usable
  }

  // MARK: - Drag

  private func dragGesture(_ blocks: [Block]) -> some Gesture {
    DragGesture(minimumDistance: 3)
      .onChanged { value in
        if let drag = volumeDrag {
          let delta = Double((drag.startY - value.location.y) / max(1, drag.height)) * 2
          let volume = min(2, max(0, drag.startVolume + delta))
          if drag.ids.count > 1 {
            state.setSelectedSoundsVolume(volume)
          } else if let id = drag.ids.first {
            state.setSoundVolume(id: id, volume)
          }
          return
        }
        if let current = marquee {
          marquee = (current.from, max(0, min(timelineWidth, value.location.x)))
          return
        }
        if dragGrab == nil {
          guard let block = hit(blocks, atX: value.startLocation.x),
                let span = state.soundSequenceRange(for: block.clip)
          else {
            // From empty space: a marquee.
            marquee = (value.startLocation.x, max(0, min(timelineWidth, value.location.x)))
            return
          }
          // Grabbed on its volume line: change the volume, not the time.
          if abs(value.startLocation.y - Self.volumeY(block.clip.volume, in: block.rect)) <= 4 {
            if !state.isSoundSelected(block.id) { state.selectSound(id: block.id) }
            let ids = Set(state.selectedSounds.map(\.id))
            volumeDrag = (ids, block.clip.volume, value.startLocation.y, block.rect.height - 6)
            NSCursor.resizeUpDown.set()
            return
          }
          // A selected sound moves with the rest of the selection; any other
          // is selected alone first.
          if !state.isSoundSelected(block.id) { state.selectSound(id: block.id) }
          dragGrab = (block.id, span.lowerBound, time(atX: value.startLocation.x) - span.lowerBound)
          state.inspectedSoundId = nil
          state.soundDragPreview = VideoEditorSoundDragPreview(
            ids: Set(state.selectedSounds.map(\.id)),
            delta: 0,
            duplicate: NSEvent.modifierFlags.contains(.option),
            snappedTime: nil
          )
          state.startScrubbing()
          NSCursor.closedHand.set()
        }
        guard let grab = dragGrab, var preview = state.soundDragPreview else { return }
        let modifiers = NSEvent.modifierFlags
        let length = (state.soundClips.first { $0.id == grab.id }).map { state.soundDuration(for: $0) } ?? 0
        let raw = time(atX: value.location.x) - grab.grabOffset
        var start = raw
        var snapped: TimeInterval?
        if !modifiers.contains(.command) {
          // The grabbed sound's start or end onto the playhead, a cut or another
          // sound when one is near; else onto 1/60 s.
          let tolerance = time(atX: Self.snapDistance) - time(atX: 0)
          let targets = state.soundSnapTargets(excluding: preview.ids)
          let best = targets.flatMap { target in [(target, target - raw), (target, target - (raw + length))] }
            .min { abs($0.1) < abs($1.1) }
          if let best, abs(best.1) <= tolerance {
            start = raw + best.1
            snapped = best.0
          } else {
            start = Self.snappedStart(raw, free: false)
          }
        }
        preview.delta = state.clampedSoundShift(ids: preview.ids, by: start - grab.origin)
        preview.snappedTime = snapped
        // Up or down onto another effect track: every carried sound moves that
        // many tracks (held at the first and last). Music stays on its lane.
        if case .effects(let from) = content,
           let grabbed = state.soundClips.first(where: { $0.id == grab.id }), !grabbed.isMusic,
           !state.soundClips.contains(where: { preview.ids.contains($0.id) && $0.isMusic }),
           let over = trackAt(laneY + value.location.y),
           let fromIndex = state.soundTracks.firstIndex(where: { $0.id == from }),
           let overIndex = state.soundTracks.firstIndex(where: { $0.id == over }) {
          preview.trackShift = overIndex - fromIndex
        } else {
          preview.trackShift = 0
        }
        preview.duplicate = preview.duplicate || modifiers.contains(.option)
        state.soundDragPreview = preview
        // The picture follows the sound grabbed, so it can be lined up with the
        // frame it belongs to.
        state.scrub(to: CMTime(seconds: max(0, grab.origin + preview.delta), preferredTimescale: 600))
      }
      .onEnded { _ in
        if let box = marquee {
          marquee = nil
          let modifiers = NSEvent.modifierFlags
          state.selectSounds(
            inSequence: time(atX: min(box.from, box.to)) ... time(atX: max(box.from, box.to)),
            music: content == .music,
            track: content.trackID,
            extending: modifiers.contains(.shift) || modifiers.contains(.command)
          )
          return
        }
        if volumeDrag != nil {
          volumeDrag = nil
          NSCursor.arrow.set()
          return
        }
        if dragGrab != nil, let preview = state.soundDragPreview {
          let landed = preview.duplicate
            ? state.duplicateSounds(ids: preview.ids, by: preview.delta, tracks: preview.trackShift)
            : state.moveSounds(ids: preview.ids, by: preview.delta, tracks: preview.trackShift)
          if !landed { NSSound.beep() }
        }
        if dragGrab != nil { state.endScrubbing() }
        dragGrab = nil
        state.soundDragPreview = nil
        NSCursor.arrow.set()
      }
  }

  /// A drag's start time: on a 1/60 s boundary unless `free`.
  static func snappedStart(_ time: TimeInterval, free: Bool) -> TimeInterval {
    let clamped = max(0, time)
    return free ? clamped : (clamped * snapRate).rounded() / snapRate
  }

  // MARK: - Adding audio

  private func presentAddPanel() {
    let panel = NSOpenPanel()
    panel.title = content == .music ? L10n.VideoProject.addMusic : L10n.VideoProject.addSoundAtPlayhead
    panel.allowedContentTypes = [.audio]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let clip = switch content {
      case .music: try state.addMusic(from: url)
      case .effects(let track): try state.addSound(from: url, atSequence: CMTimeGetSeconds(state.currentTime), track: track)
      }
      state.selectSound(id: clip.id)
      state.inspectedSoundId = clip.id
    } catch {
      let alert = NSAlert()
      alert.messageText = L10n.VideoProject.addAudioFailed
      alert.informativeText = error.localizedDescription
      alert.addButton(withTitle: L10n.Common.ok)
      alert.runModal()
    }
  }

  // MARK: - Inspector

  private func inspectorBinding(for id: String) -> Binding<Bool> {
    Binding(
      get: { state.inspectedSoundId == id },
      set: { isPresented in
        if !isPresented, state.inspectedSoundId == id { state.inspectedSoundId = nil }
      }
    )
  }

  // MARK: - Context Menu

  @ViewBuilder
  private func contextMenu(_ blocks: [Block]) -> some View {
    let target = hoverLocation.flatMap { hit(blocks, atX: $0.x)?.clip } ?? state.selectedSound
    if state.project != nil {
      Button {
        let track: String? = if case .effects(let id) = content { id } else { nil }
        state.soundLibraryRequest = .add(atSequence: CMTimeGetSeconds(state.currentTime), track: track)
      } label: {
        Label(L10n.VideoProject.addFromLibrary, systemImage: "books.vertical")
      }
      Button {
        presentAddPanel()
      } label: {
        Label(
          content == .music ? L10n.VideoProject.addMusic : L10n.VideoProject.addSoundAtPlayhead,
          systemImage: "plus"
        )
      }
      if content != .music, !state.effectSounds.isEmpty {
        Button {
          state.selectAllSoundEffects()
        } label: {
          Label(L10n.VideoProject.selectAllSounds, systemImage: "checkmark.rectangle.stack")
        }
      }
      if content != .music {
        Button {
          state.addSoundTrack()
        } label: {
          Label(L10n.VideoProject.newTrack, systemImage: "plus.rectangle.on.rectangle")
        }
      }
      if state.canPasteSounds {
        let at = hoverLocation.map { time(atX: $0.x) } ?? CMTimeGetSeconds(state.currentTime)
        Button {
          state.pasteSounds(atSequence: at)
        } label: {
          Label(L10n.VideoProject.pasteSoundsHere, systemImage: "doc.on.clipboard")
        }
      }
      if target != nil { Divider() }
    }
    if content != .music, state.project != nil {
      Button {
        state.recordTarget = content.trackID
        if let hover = hoverLocation { state.seek(to: CMTime(seconds: time(atX: hover.x), preferredTimescale: 600)) }
        state.toggleRecording()
      } label: {
        Label(L10n.VideoProject.recordHere, systemImage: "record.circle")
      }
      .disabled(state.isRecording)
    }
    if let clip = target {
      if clip.take != nil {
        Button {
          state.openAudioProducer(for: clip.id)
        } label: {
          Label(L10n.VideoProject.openAudioProducer, systemImage: "slider.vertical.3")
        }
        Divider()
      }
      Button {
        state.auditionSound(id: clip.id)
      } label: {
        Label(L10n.VideoProject.play, systemImage: "play")
      }
      Button {
        state.selectSound(id: clip.id)
        state.inspectedSoundId = clip.id
      } label: {
        Label(L10n.VideoProject.editSound, systemImage: "slider.horizontal.3")
      }
      Button {
        if !state.isSoundSelected(clip.id) { state.selectSound(id: clip.id) }
        state.duplicateSelectedSounds()
      } label: {
        Label(L10n.VideoProject.duplicateSounds, systemImage: "plus.square.on.square")
      }
      .keyboardShortcut("d", modifiers: .command)
      Button {
        if !state.isSoundSelected(clip.id) { state.selectSound(id: clip.id) }
        state.copySelectedSounds()
      } label: {
        Label(L10n.VideoProject.copySounds, systemImage: "doc.on.doc")
      }
      .keyboardShortcut("c", modifiers: .command)
      if !clip.isMusic {
        Button {
          state.selectSound(id: clip.id)
          state.soundLibraryRequest = .replace(soundID: clip.id)
        } label: {
          Label(L10n.VideoProject.replaceSound, systemImage: "arrow.triangle.2.circlepath")
        }
        Button {
          state.selectAllSharingSound(with: clip.id)
        } label: {
          Label(
            L10n.VideoProject.selectAllWithSound(state.soundsSharingSound(with: clip.id).count),
            systemImage: "checklist"
          )
        }
        let others = state.soundTracks.filter { $0.id != clip.trackID }
        if !others.isEmpty {
          Menu {
            ForEach(others) { track in
              Button(track.label) {
                if !state.isSoundSelected(clip.id) { state.selectSound(id: clip.id) }
                state.moveSelectedSounds(toTrack: track.id)
              }
            }
          } label: {
            Label(L10n.VideoProject.moveToTrackMenu, systemImage: "arrow.up.and.down.square")
          }
        }
      }
      Button {
        state.toggleSoundMuted(id: clip.id)
      } label: {
        Label(clip.isMuted ? L10n.VideoProject.unmute : L10n.VideoProject.mute,
              systemImage: clip.isMuted ? "speaker.wave.2" : "speaker.slash")
      }
      let others = state.soundsOfSameKind(as: clip.id)
      if others > 0 {
        Button {
          state.applySoundToAllOfKind(id: clip.id)
        } label: {
          Label(L10n.VideoProject.applyToAll(kind: clip.kind, count: others + 1), systemImage: "square.on.square")
        }
      }
      Button {
        state.resetSound(id: clip.id)
      } label: {
        Label(L10n.VideoProject.reset, systemImage: "arrow.counterclockwise")
      }
      Divider()
      Button(role: .destructive) {
        if state.isSoundSelected(clip.id), state.selectedSounds.count > 1 {
          state.deleteSelectedSounds()
        } else {
          state.deleteSound(id: clip.id)
        }
      } label: {
        Label(L10n.VideoProject.deleteSound, systemImage: "trash")
      }
    }
  }
}
