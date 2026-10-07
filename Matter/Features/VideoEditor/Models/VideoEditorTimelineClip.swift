//
//  VideoEditorTimelineClip.swift
//  Matter
//
//  The video editor timeline is an ordered sequence of pieces (clips), each placed
//  at its own position on the timeline. Pieces never overlap; the time between two
//  pieces, or before the first, is space that plays as black and silence.
//
//  Trimming keeps a piece in place: pulling its left edge in moves the in-point and
//  the timeline start together, so the right edge stays put and space opens before
//  it; pulling the right edge in leaves space after it. Cutting splits a piece in two
//  at the same spot, deleting a piece closes up (everything after moves left by its
//  length), and removing a space joins the pieces either side of it.
//
//  Replaces the "fixed structural slot" model, where trimmed-out footage stayed on
//  the timeline as a dimmed part of its piece and playback skipped it.
//

import Foundation

/// One piece of the timeline: a window onto some source asset, placed at a time.
///
/// Trimming is **non-destructive** — a clip keeps `sourceDuration` for its whole
/// backing asset, so dragging an edge outward restores frames trimmed away earlier,
/// as far as the neighbouring pieces allow.
nonisolated struct TimelineClip: Identifiable, Equatable, Hashable, Codable {
  /// Which asset backs this clip.
  enum Source: Equatable, Hashable, Codable {
    /// The recording being edited (`state.asset` / `state.sourceURL`).
    case primary
    /// A video appended or inserted by the user.
    case file(url: URL)
  }

  let id: UUID
  let source: Source
  /// Full length of the backing asset — the bound for non-destructive re-extension.
  let sourceDuration: TimeInterval
  /// In-point within the backing asset.
  var sourceStart: TimeInterval
  /// Out-point within the backing asset.
  var sourceEnd: TimeInterval
  /// Where the piece starts on the timeline. Nil means "right after the previous
  /// piece": recipes saved before pieces had positions decode that way, so an old
  /// session opens contiguous, exactly as it was cut.
  var timelineStart: TimeInterval?

  /// Shortest a clip may be trimmed. Splitting also refuses to create anything shorter.
  static let minDuration: TimeInterval = 0.1

  var duration: TimeInterval {
    max(0, sourceEnd - sourceStart)
  }

  var isPrimary: Bool {
    if case .primary = source { return true }
    return false
  }

  var url: URL? {
    if case .file(let url) = source { return url }
    return nil
  }

  /// Source range as a range value, for intersection math.
  var sourceRange: ClosedRange<TimeInterval> {
    sourceStart ... max(sourceStart, sourceEnd)
  }

  init(
    id: UUID = UUID(),
    source: Source,
    sourceDuration: TimeInterval,
    sourceStart: TimeInterval = 0,
    sourceEnd: TimeInterval? = nil,
    timelineStart: TimeInterval? = nil
  ) {
    self.id = id
    self.source = source
    self.sourceDuration = max(0, sourceDuration)
    self.timelineStart = timelineStart.map { max(0, $0) }

    let start = max(0, min(sourceStart, self.sourceDuration))
    let end = min(self.sourceDuration, sourceEnd ?? self.sourceDuration)
    self.sourceStart = start
    // Keep the clip at least `minDuration` long, preferring to extend the out-point
    // and falling back to pulling the in-point back when there is no room after it.
    if end - start < Self.minDuration {
      if start + Self.minDuration <= self.sourceDuration {
        self.sourceEnd = start + Self.minDuration
      } else {
        self.sourceEnd = self.sourceDuration
        self.sourceStart = max(0, self.sourceDuration - Self.minDuration)
      }
    } else {
      self.sourceEnd = end
    }
  }

  /// The same piece placed at another timeline position.
  func placed(at timelineStart: TimeInterval) -> TimelineClip {
    var clip = self
    clip.timelineStart = max(0, timelineStart)
    return clip
  }

  func contains(sourceTime: TimeInterval) -> Bool {
    sourceTime >= sourceStart && sourceTime < sourceEnd
  }
}

// Saved recipes carry `slotStart`/`slotEnd` from the slot model and no position;
// both are ignored on decode, so those pieces open contiguous.
extension TimelineClip {
  private enum CodingKeys: String, CodingKey {
    case id, source, sourceDuration, sourceStart, sourceEnd, timelineStart
  }

  nonisolated init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(UUID.self, forKey: .id),
      source: container.decode(Source.self, forKey: .source),
      sourceDuration: container.decode(TimeInterval.self, forKey: .sourceDuration),
      sourceStart: container.decode(TimeInterval.self, forKey: .sourceStart),
      sourceEnd: container.decode(TimeInterval.self, forKey: .sourceEnd),
      timelineStart: container.decodeIfPresent(TimeInterval.self, forKey: .timelineStart)
    )
  }

  nonisolated func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(source, forKey: .source)
    try container.encode(sourceDuration, forKey: .sourceDuration)
    try container.encode(sourceStart, forKey: .sourceStart)
    try container.encode(sourceEnd, forKey: .sourceEnd)
    try container.encodeIfPresent(timelineStart, forKey: .timelineStart)
  }
}

// MARK: - Sequence Layout

/// Pure math laying clips out on the timeline and mapping between timeline time
/// (what the playhead, the effect lanes, preview and export use) and source time
/// (what a clip's own asset needs).
nonisolated enum TimelineSequence {
  /// A clip together with the span it occupies on the timeline.
  struct Placement: Identifiable, Equatable {
    let clip: TimelineClip
    let index: Int
    let start: TimeInterval
    let end: TimeInterval

    var id: UUID {
      clip.id
    }

    var duration: TimeInterval {
      max(0, end - start)
    }

    func contains(_ timelineTime: TimeInterval) -> Bool {
      timelineTime >= start && timelineTime < end
    }

    /// Source time corresponding to a timeline time inside this placement.
    func sourceTime(at timelineTime: TimeInterval) -> TimeInterval {
      clip.sourceStart + max(0, min(timelineTime - start, duration))
    }

    /// Timeline time corresponding to a source time inside this clip.
    func sequenceTime(atSource sourceTime: TimeInterval) -> TimeInterval {
      start + max(0, min(sourceTime - clip.sourceStart, duration))
    }
  }

  /// Time on the timeline with no piece over it: before the first piece or between
  /// two. There is never space after the last piece — the timeline ends there.
  struct Gap: Equatable, Hashable {
    let start: TimeInterval
    let end: TimeInterval
    /// Index (in `clips`) of the piece that follows the space.
    let nextIndex: Int

    var duration: TimeInterval {
      max(0, end - start)
    }

    func contains(_ timelineTime: TimeInterval) -> Bool {
      timelineTime >= start && timelineTime < end
    }
  }

  /// Space shorter than this is a rounding seam, not something to show or remove.
  static let minGap: TimeInterval = 0.01

  /// Lay clips out in array order at their own positions. A position that would
  /// overlap the previous piece (or a missing one) puts the piece right after it.
  static func layout(_ clips: [TimelineClip]) -> [Placement] {
    var placements: [Placement] = []
    var cursor: TimeInterval = 0
    for (index, clip) in clips.enumerated() {
      let duration = clip.duration
      guard duration > 0.0001 else { continue }
      var start = max(cursor, clip.timelineStart ?? cursor)
      // Below `minGap` a space is only float drift: snap the piece to its neighbour.
      if start - cursor < minGap { start = cursor }
      placements.append(Placement(clip: clip, index: index, start: start, end: start + duration))
      cursor = start + duration
    }
    return placements
  }

  /// The clips with every position written out, as `layout` resolves them.
  static func positioned(_ clips: [TimelineClip]) -> [TimelineClip] {
    var resolved = clips
    for placement in layout(clips) {
      resolved[placement.index].timelineStart = placement.start
    }
    return resolved
  }

  /// The spaces on the timeline, in order.
  static func gaps(_ clips: [TimelineClip]) -> [Gap] {
    gaps(in: layout(clips))
  }

  static func gaps(in placements: [Placement]) -> [Gap] {
    var gaps: [Gap] = []
    var cursor: TimeInterval = 0
    for placement in placements {
      if placement.start - cursor >= minGap {
        gaps.append(Gap(start: cursor, end: placement.start, nextIndex: placement.index))
      }
      cursor = placement.end
    }
    return gaps
  }

  /// Timeline length: the end of the last piece, spaces included.
  static func duration(_ clips: [TimelineClip]) -> TimeInterval {
    layout(clips).last?.end ?? 0
  }

  /// Placement covering a timeline time; the last placement answers for the exact
  /// end of the timeline so a playhead parked at the tail still has a clip. Nil over
  /// a space.
  static func placement(at timelineTime: TimeInterval, in placements: [Placement]) -> Placement? {
    if let match = placements.first(where: { $0.contains(timelineTime) }) { return match }
    guard let last = placements.last, timelineTime >= last.end - 0.0001 else { return nil }
    return last
  }

  /// Placement whose material is under a timeline time (nil over a space).
  static func activePlacement(at timelineTime: TimeInterval, in placements: [Placement]) -> Placement? {
    placements.first(where: { $0.contains(timelineTime) })
  }

  /// The space under a timeline time, if any.
  static func gap(at timelineTime: TimeInterval, in placements: [Placement]) -> Gap? {
    gaps(in: placements).first { $0.contains(timelineTime) }
  }

  // MARK: Edits

  /// Remove the space `gap`: every piece after it moves left by its length.
  static func removingGap(_ gap: Gap, from clips: [TimelineClip]) -> [TimelineClip] {
    shifted(positioned(clips), from: gap.end, by: -gap.duration)
  }

  /// Remove every space: the pieces close up from zero, in order.
  static func removingAllGaps(from clips: [TimelineClip]) -> [TimelineClip] {
    var cursor: TimeInterval = 0
    var packed = clips
    for placement in layout(clips) {
      packed[placement.index].timelineStart = cursor
      cursor += placement.duration
    }
    return packed
  }

  /// Delete one piece and close up: everything after it moves left by its length.
  /// The space before it, if any, stays.
  static func removingClip(at index: Int, from clips: [TimelineClip]) -> [TimelineClip] {
    var resolved = positioned(clips)
    guard resolved.indices.contains(index) else { return resolved }
    let removed = resolved.remove(at: index)
    let start = removed.timelineStart ?? 0
    return shifted(resolved, from: start + removed.duration, by: -removed.duration)
  }

  /// Insert a piece at `index`: it takes the start of the piece that was there (or
  /// the timeline end), and everything from there on moves right by its length.
  static func inserting(_ clip: TimelineClip, at index: Int, into clips: [TimelineClip]) -> [TimelineClip] {
    var resolved = positioned(clips)
    let target = max(0, min(index, resolved.count))
    let start = target < resolved.count
      ? (resolved[target].timelineStart ?? 0)
      : duration(resolved)
    resolved = shifted(resolved, from: start, by: clip.duration)
    resolved.insert(clip.placed(at: start), at: target)
    return resolved
  }

  /// Reorder: the piece moves to `toIndex` and the pieces are laid out again with
  /// each space kept in its slot (the n-th space still precedes the n-th piece), so
  /// a reorder never opens or closes space.
  static func moving(from: Int, to toIndex: Int, in clips: [TimelineClip]) -> [TimelineClip] {
    guard clips.indices.contains(from) else { return clips }
    let target = max(0, min(toIndex, clips.count - 1))
    let placements = layout(clips)
    var lead: [TimeInterval] = []
    var cursor: TimeInterval = 0
    for placement in placements {
      lead.append(placement.start - cursor)
      cursor = placement.end
    }
    var reordered = clips
    let clip = reordered.remove(at: from)
    reordered.insert(clip, at: target)
    cursor = 0
    for index in reordered.indices {
      cursor += index < lead.count ? lead[index] : 0
      reordered[index].timelineStart = cursor
      cursor += reordered[index].duration
    }
    return reordered
  }

  /// How far a piece's edges may travel: its in-point no earlier than the source
  /// start or than what fits after the previous piece, its out-point no later than
  /// the source end or the next piece.
  static func trimBounds(
    forClipAt index: Int,
    in clips: [TimelineClip]
  ) -> (minSourceStart: TimeInterval, maxSourceEnd: TimeInterval)? {
    let placements = layout(clips)
    guard let position = placements.firstIndex(where: { $0.index == index }) else { return nil }
    let placement = placements[position]
    let previousEnd = position > 0 ? placements[position - 1].end : 0
    let nextStart = position + 1 < placements.count ? placements[position + 1].start : .infinity
    let clip = placement.clip
    return (
      max(0, clip.sourceStart - (placement.start - previousEnd)),
      min(clip.sourceDuration, clip.sourceEnd + (nextStart - placement.end))
    )
  }

  /// Every piece starting at or after `time` moves by `delta`.
  private static func shifted(_ clips: [TimelineClip], from time: TimeInterval, by delta: TimeInterval) -> [TimelineClip] {
    clips.map { clip in
      guard let start = clip.timelineStart, start >= time - 0.0001 else { return clip }
      return clip.placed(at: start + delta)
    }
  }
}
