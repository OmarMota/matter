//
//  VideoEditorState.swift
//  Matter
//
//  Central state management for video editor
//

import AppKit
import AVFoundation
import Combine
import SwiftUI

// MARK: - Left Sidebar Panel

/// Entries of the collapsed left rail: the canvas/background configuration and
/// the zoom item configuration (moved from the former right sidebar).
enum VideoEditorLeftSidebarPanel: Hashable, CaseIterable {
  case background
  case zoom
}

// MARK: - Timeline Tool

/// The two pointer tools on the timeline, like every editor: Select picks a piece
/// and trims it by its handles, Cut splits a piece where you click.
enum VideoEditorTimelineTool: Hashable {
  case select
  case cut
}

/// AVPlayer callbacks and schedule access are serialized on `queue`. Observer
/// registration and removal happen on the owning editor actor.
private nonisolated final class VideoEditorPreviewRateController: @unchecked Sendable {
  struct Span: Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let rate: Float
  }

  private let player: AVPlayer
  private let queue = DispatchQueue(label: "com.matter.video-editor.preview-rate", qos: .userInitiated)
  private var spans: [Span] = []
  private var item: AVPlayerItem?
  private var enabled = false
  private var wantsPlayback = false
  private var generation = 0
  private var boundaryObserver: Any?
  private var periodicObserver: Any?
  private var seekLandingTimer: DispatchSourceTimer?
  private var pendingSeekTarget: TimeInterval?
  private var seekLandingReady = false
  private var seekLandingDeadline: TimeInterval = 0
  /// A seek whose completion never fires (a zero-tolerance request AVPlayer cannot
  /// satisfy, e.g. the exact media start of a recording with non-zero first-frame
  /// PTS) must not block the Play intent forever. The gate force-opens after this.
  private static let seekLandingTimeout: TimeInterval = 2.0

  init(player: AVPlayer) {
    self.player = player
  }

  @discardableResult
  func configure(spans: [Span], item: AVPlayerItem?, enabled: Bool, wantsPlayback: Bool) -> Int {
    let currentGeneration = queue.sync {
      generation += 1
      self.spans = spans
      self.item = item
      self.enabled = enabled
      self.wantsPlayback = wantsPlayback
      self.seekLandingTimer?.cancel()
      self.seekLandingTimer = nil
      self.pendingSeekTarget = nil
      self.seekLandingReady = false
      self.seekLandingDeadline = 0
      return generation
    }
    removeObservers()

    if item != nil, spans.contains(where: { abs($0.rate - 1) > 0.001 }) {
      let boundaries = zip(spans, spans.dropFirst()).compactMap { previous, next -> NSValue? in
        guard abs(previous.rate - next.rate) > 0.001 else { return nil }
        return NSValue(time: CMTime(seconds: next.start, preferredTimescale: 600))
      }
      if !boundaries.isEmpty {
        boundaryObserver = player.addBoundaryTimeObserver(
          forTimes: boundaries,
          queue: queue
        ) { [weak self] in
          self?.reconcile(expectedGeneration: currentGeneration)
        }
      }

      // AVPlayer may omit an individual boundary callback. The separate
      // periodic observer reads the current item position as a fallback.
      periodicObserver = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
        queue: queue
      ) { [weak self] _ in
        self?.reconcile(expectedGeneration: currentGeneration)
      }
    }

    queue.async { [weak self] in
      self?.reconcile(expectedGeneration: currentGeneration)
    }
    return currentGeneration
  }

  func setEnabled(_ enabled: Bool) {
    let currentGeneration = queue.sync {
      self.enabled = enabled
      return generation
    }
    if enabled {
      queue.async { [weak self] in
        self?.reconcile(expectedGeneration: currentGeneration)
      }
    }
  }

  func setPlaybackIntent(_ wantsPlayback: Bool) {
    let currentGeneration = queue.sync {
      self.wantsPlayback = wantsPlayback
      if !wantsPlayback { enabled = false }
      return generation
    }
    if wantsPlayback {
      queue.async { [weak self] in
        guard let self, self.generation == currentGeneration, self.seekLandingReady else { return }
        self.startPlaybackAtCurrentTime()
      }
    }
  }

  /// Keep the old item parked while a seek is in flight. AVPlayer can land a seek
  /// before its completion is delivered on the busy main queue, so check the
  /// actual item position on our own serial queue as well.
  func awaitSeekLanding(at sourceTime: TimeInterval, ifGeneration expectedGeneration: Int) {
    queue.sync {
      guard generation == expectedGeneration else { return }
      pendingSeekTarget = sourceTime
      seekLandingReady = false
      seekLandingDeadline = ProcessInfo.processInfo.systemUptime + Self.seekLandingTimeout
      seekLandingTimer?.cancel()
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5))
      timer.setEventHandler { [weak self] in
        self?.checkSeekLanding(expectedGeneration: expectedGeneration)
      }
      seekLandingTimer = timer
      timer.resume()
    }
  }

  /// A newer seek changes the generation; Pause clears intent.
  func resumeAfterSeek(ifGeneration expectedGeneration: Int) {
    queue.async { [weak self] in
      guard let self, self.generation == expectedGeneration else { return }
      self.finishSeekLanding()
    }
  }

  func invalidate() {
    queue.sync {
      generation += 1
      enabled = false
      wantsPlayback = false
      seekLandingTimer?.cancel()
      seekLandingTimer = nil
      pendingSeekTarget = nil
      seekLandingReady = false
      seekLandingDeadline = 0
    }
    removeObservers()
  }

  private func removeObservers() {
    if let boundaryObserver {
      player.removeTimeObserver(boundaryObserver)
      self.boundaryObserver = nil
    }
    if let periodicObserver {
      player.removeTimeObserver(periodicObserver)
      self.periodicObserver = nil
    }
  }

  private func checkSeekLanding(expectedGeneration: Int) {
    guard generation == expectedGeneration,
          let pendingSeekTarget,
          let item,
          player.currentItem === item
    else { return }
    let time = player.currentTime()
    guard time.isNumeric else { return }
    // The seek completion may never fire for an unsatisfiable request; open the
    // gate after the timeout so the Play intent cannot hang.
    if ProcessInfo.processInfo.systemUptime >= seekLandingDeadline {
      finishSeekLanding()
      return
    }
    guard abs(CMTimeGetSeconds(time) - pendingSeekTarget) <= 0.05
    else { return }
    finishSeekLanding()
  }

  private func finishSeekLanding() {
    seekLandingTimer?.cancel()
    seekLandingTimer = nil
    pendingSeekTarget = nil
    seekLandingReady = true
    if wantsPlayback { startPlaybackAtCurrentTime() }
  }

  private func startPlaybackAtCurrentTime() {
    guard let item, player.currentItem === item else { return }
    let time = player.currentTime()
    guard time.isNumeric else { return }
    enabled = true
    let sourceTime = CMTimeGetSeconds(time)
    let targetRate = spans.first(where: {
      sourceTime >= $0.start && sourceTime < $0.end
    })?.rate ?? 1
    player.defaultRate = targetRate
    if player.rate == 0 {
      player.play()
    } else if abs(player.rate - targetRate) > 0.001 {
      player.rate = targetRate
    }
  }

  private func reconcile(expectedGeneration: Int) {
    guard generation == expectedGeneration,
          enabled,
          let item,
          player.currentItem === item
    else { return }
    let time = player.currentTime()
    guard time.isNumeric else { return }
    let sourceTime = CMTimeGetSeconds(time)
    let targetRate = spans.first(where: { sourceTime >= $0.start && sourceTime < $0.end })?.rate ?? 1
    if abs(player.defaultRate - targetRate) > 0.001 {
      player.defaultRate = targetRate
    }
    // A zero rate may be a user pause or AVPlayer waiting for media. This
    // observer changes speed only while the transport is already moving.
    if player.rate > 0, abs(player.rate - targetRate) > 0.001 {
      player.rate = targetRate
    }
  }
}

// MARK: - Editor Action (Undo/Redo Support)

/// Represents an undoable editor action
enum EditorAction: Equatable {
  case trimStart(old: CMTime, new: CMTime)
  case trimEnd(old: CMTime, new: CMTime)
  case addZoom(segment: ZoomSegment)
  case removeZoom(segment: ZoomSegment)
  case updateZoom(old: ZoomSegment, new: ZoomSegment)
  case addSpeed(segment: SpeedSegment)
  case removeSpeed(segment: SpeedSegment)
  case updateSpeed(old: SpeedSegment, new: SpeedSegment)
  case toggleMute(old: Bool, new: Bool)
  case updateBackground(
    oldStyle: BackgroundStyle, newStyle: BackgroundStyle,
    oldPadding: CGFloat, newPadding: CGFloat,
    oldShadow: CGFloat, newShadow: CGFloat,
    oldCorner: CGFloat, newCorner: CGFloat
  )
  case updateClip(old: TimelineClip, new: TimelineClip)
  case moveClip(id: UUID, fromIndex: Int, toIndex: Int)
  case splitClip(original: TimelineClip, index: Int, first: TimelineClip, second: TimelineClip)
  /// A whole-sequence edit (delete a piece, insert, remove space, delete before/after
  /// the playhead) undone in one step.
  case replaceClips(old: [TimelineClip], new: [TimelineClip])
  /// Any edit on the Sounds lane (move, volume, preset, delete…) as a whole-lane
  /// snapshot. Slider drags coalesce into one entry.
  case replaceSoundClips(old: [VideoEditorSoundClip], new: [VideoEditorSoundClip])
  /// The Sounds / Music lane headers' level and mute.
  case laneMix(old: VideoEditorLaneMix, new: VideoEditorLaneMix)
}

/// Playback state changes frequently, so it stays isolated from the broader editor model.
@MainActor
final class VideoEditorPlaybackState: ObservableObject {
  @Published private(set) var currentTime: CMTime = .zero
  @Published private(set) var isPlaying: Bool = false
  @Published private(set) var isScrubbing: Bool = false

  var formattedCurrentTime: String {
    Self.formatTime(currentTime)
  }

  func setCurrentTime(_ time: CMTime) {
    guard CMTimeCompare(currentTime, time) != 0 else { return }
    currentTime = time
  }

  func setPlaying(_ value: Bool) {
    guard isPlaying != value else { return }
    isPlaying = value
  }

  func setScrubbing(_ value: Bool) {
    guard isScrubbing != value else { return }
    isScrubbing = value
  }

  private static func formatTime(_ time: CMTime) -> String {
    let totalSeconds = Int(CMTimeGetSeconds(time))
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60

    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }

    return String(format: "%02d:%02d", minutes, seconds)
  }
}

/// Observable state for video editor window
@MainActor
final class VideoEditorState: ObservableObject {
  private struct AutoFocusPathInput: Equatable {
    let zoomType: ZoomType
    let zoomLevel: CGFloat
    let followSpeed: Double
    let focusMargin: CGFloat

    init(segment: ZoomSegment) {
      zoomType = segment.zoomType
      zoomLevel = segment.zoomLevel
      followSpeed = segment.followSpeed
      focusMargin = segment.focusMargin
    }
  }

  private struct FrameExtractionProfile {
    let frameCount: Int
    let tolerance: CMTime
    let strategyLabel: String
  }

  // MARK: - Video Source

  private(set) var sourceURL: URL {
    didSet {
      guard sourceURL != oldValue else { return }
      sourceSizeTask?.cancel()
      sourceSizeTask = nil
      cachedSourceFileSize = nil
      recalculateEstimatedFileSize()
    }
  }
  /// Original file URL to replace (used for "Replace Original" functionality)
  private(set) var originalURL: URL
  private(set) var assetURL: URL
  /// The source used to render the current authoring recipe. For a restored
  /// session this is the private master snapshot, not the already-rendered file.
  var editingSourceURL: URL {
    assetURL
  }
  let asset: AVAsset
  let player: AVPlayer
  let playbackState = VideoEditorPlaybackState()
  /// Timeline zoom/scroll window (UI-only, not undoable).
  let timelineViewport = VideoEditorTimelineViewport()

  // MARK: - Metadata

  @Published private(set) var duration: CMTime = .zero
  @Published private(set) var naturalSize: CGSize = .zero
  /// False once loading finds the file has sound but no picture.
  @Published private(set) var hasVideoTrack = true
  /// Frames per second of the recording, for one-frame steps.
  @Published private(set) var frameRate: Double = 30
  @Published private(set) var audioTrackRoles: [VideoEditorAudioTrackRole] = []

  // MARK: - Trim Range

  /// Trim window on the PRIMARY asset.
  ///
  /// For video the clip sequence is the source of truth, so this is derived: the
  /// earliest primary in-point and the latest primary out-point. GIF has no clip
  /// sequence (no `AVAsset`), so it keeps its own storage.
  var trimStart: CMTime {
    get {
      if isGIF { return gifTrimStart }
      let starts = clips.filter(\.isPrimary).map(\.sourceStart)
      return CMTime(seconds: starts.min() ?? 0, preferredTimescale: 600)
    }
    set {
      guard !isGIF else {
        gifTrimStart = newValue
        return
      }
      guard let first = clips.first(where: \.isPrimary) else { return }
      updateClip(id: first.id, sourceStart: CMTimeGetSeconds(newValue))
    }
  }

  var trimEnd: CMTime {
    get {
      if isGIF { return gifTrimEnd }
      let ends = clips.filter(\.isPrimary).map(\.sourceEnd)
      return CMTime(seconds: ends.max() ?? CMTimeGetSeconds(duration), preferredTimescale: 600)
    }
    set {
      guard !isGIF else {
        gifTrimEnd = newValue
        return
      }
      guard let last = clips.last(where: \.isPrimary) else { return }
      updateClip(id: last.id, sourceEnd: CMTimeGetSeconds(newValue))
    }
  }

  private var gifTrimStart: CMTime = .zero
  private var gifTrimEnd: CMTime = .zero

  // MARK: - Speed Segments (Timelapse)

  @Published var speedSegments: [SpeedSegment] = [] {
    didSet {
      guard speedSegments != oldValue else { return }
      cachedSequenceMap = nil
      scheduleSpeedPreviewRebuild()
      updateHasUnsavedChanges()
      recalculateEstimatedFileSize()
    }
  }

  @Published var selectedSpeedId: UUID? = nil

  // MARK: - Timeline Clips (the sequence)

  /// The pieces in timeline order, each at its own position — the single source
  /// of truth for the timeline.
  ///
  /// Seeded with one primary clip spanning the whole asset. Splitting divides a clip,
  /// deleting a piece closes up, trims leave space, and an inserted video is just
  /// another element. Every position is written out (see `TimelineSequence.positioned`).
  @Published private(set) var clips: [TimelineClip] = [] {
    didSet {
      guard clips != oldValue else { return }
      invalidateTimelineCaches()
      if selectedGapStart != nil, selectedGap == nil {
        selectedGapStart = nil
      }
      scheduleSpeedPreviewRebuild()
      updateHasUnsavedChanges()
      updateClipActionAvailability()
    }
  }

  @Published private(set) var selectedClipId: UUID? = nil
  /// Start of the selected space, if a space (not a piece) is selected.
  @Published private(set) var selectedGapStart: TimeInterval? = nil
  @Published private(set) var canSplitAtPlayhead: Bool = false
  @Published private(set) var canDeleteSelectedClip: Bool = false
  /// The pointer tool on the timeline (V / C).
  @Published var timelineTool: VideoEditorTimelineTool = .select
  /// Aspect locked for the Custom size crop (width / height); nil is Free. UI only.
  @Published var cropAspect: CGFloat? = nil

  /// Frame strips for inserted clips. The primary recording's strip lives in
  /// `frameThumbnails`; this covers every other asset on the timeline.
  let clipThumbnailCache = VideoEditorClipThumbnailCache()
  /// Loudness peaks for the audio lane, per asset.
  let waveformCache = VideoEditorWaveformCache()

  private var cachedPlacements: [TimelineSequence.Placement]?
  private var cachedPlacementLookup: [UUID: TimelineSequence.Placement]?
  private var cachedSequenceMap: TimelineSequenceMap?
  private var cachedGaps: [TimelineSequence.Gap]?
  private var cachedTimelineDuration: CMTime?
  private var mappedAutoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:]
  private var timelineLayoutRevision: UInt64 = 0
  private var mappedAutoFocusBuildTask: Task<Void, Never>?
  @Published private(set) var autoFocusPathRevision: UInt64 = 0
  /// Assets backing `.file` clips, keyed by URL so duplicated clips share one asset.
  private var clipAssets: [URL: AVAsset] = [:]

  private func invalidateTimelineCaches() {
    cachedPlacements = nil
    cachedPlacementLookup = nil
    cachedGaps = nil
    cachedTimelineDuration = nil
    cachedSequenceMap = nil
    timelineLayoutRevision &+= 1
    scheduleMappedAutoFocusPaths()
    recalculateEstimatedFileSize()
  }

  /// Clips laid out on the timeline at their positions.
  var placements: [TimelineSequence.Placement] {
    if let cached = cachedPlacements { return cached }
    let laid = TimelineSequence.layout(clips)
    cachedPlacements = laid
    return laid
  }

  private func placementForClip(_ id: UUID?) -> TimelineSequence.Placement? {
    guard let id else { return nil }
    if cachedPlacementLookup == nil {
      cachedPlacementLookup = Dictionary(uniqueKeysWithValues: placements.map { ($0.clip.id, $0) })
    }
    return cachedPlacementLookup?[id]
  }

  /// The spaces between pieces (and before the first), in order.
  var gaps: [TimelineSequence.Gap] {
    if let cachedGaps { return cachedGaps }
    let result = TimelineSequence.gaps(in: placements)
    cachedGaps = result
    return result
  }

  var hasGaps: Bool {
    !gaps.isEmpty
  }

  /// The selected space, if a space is selected.
  var selectedGap: TimelineSequence.Gap? {
    guard let start = selectedGapStart else { return nil }
    return gaps.first { abs($0.start - start) < 0.001 }
  }

  /// Length of the exported sequence before speed: the timeline, spaces included.
  var sequenceDuration: TimeInterval {
    CMTimeGetSeconds(timelineDuration)
  }

  /// Sequence → output map (speed applied). Cached.
  var sequenceMap: TimelineSequenceMap {
    if let cached = cachedSequenceMap { return cached }
    let map = TimelineSequenceMap(clips: clips, speedSegments: speedSegments)
    cachedSequenceMap = map
    return map
  }

  /// Timeline length: the end of the last piece, spaces included. GIF has no clip
  /// sequence, so it falls back to its duration.
  var timelineDuration: CMTime {
    if isGIF { return duration }
    if let cachedTimelineDuration { return cachedTimelineDuration }
    let result = CMTime(seconds: TimelineSequence.duration(clips), preferredTimescale: 600)
    cachedTimelineDuration = result
    return result
  }

  var formattedTimelineDuration: String {
    formatTime(timelineDuration)
  }

  /// True once the user has split, deleted, reordered, inserted anything, or left
  /// space — i.e. the sequence is no longer a single primary clip at zero and needs
  /// the composition export path.
  var hasSequenceEdits: Bool {
    clips.count > 1 || clips.contains { !$0.isPrimary } || hasGaps
  }

  /// True when any clip comes from a file the user added.
  var hasInsertedClips: Bool {
    clips.contains { !$0.isPrimary }
  }

  var selectedClip: TimelineClip? {
    guard let id = selectedClipId else { return nil }
    return clips.first { $0.id == id }
  }

  // MARK: - Sequence Lookups

  /// Placement covering a sequence time.
  func placement(atSequence t: TimeInterval) -> TimelineSequence.Placement? {
    TimelineSequence.placement(at: t, in: placements)
  }

  /// Placement holding the playhead (nil while the playhead is over a space).
  var activePlacement: TimelineSequence.Placement? {
    TimelineSequence.activePlacement(at: CMTimeGetSeconds(currentTime), in: placements)
  }

  /// Sequence start of a clip.
  func sequenceStart(ofClip id: UUID) -> TimeInterval? {
    placementForClip(id)?.start
  }

  /// Which clip plays at a sequence time, and where in its source asset.
  func sourceContext(atSequence t: TimeInterval) -> (clip: TimelineClip, sourceTime: TimeInterval)? {
    guard let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return nil }
    return (placement.clip, placement.sourceTime(at: t))
  }

  /// The space under a timeline time, if any.
  func gap(atTimeline t: TimeInterval) -> TimelineSequence.Gap? {
    gaps.first { $0.contains(t) }
  }

  /// True when the playhead is over a space: the picture is black, the sound silent.
  var isPlayheadOverGap: Bool {
    !isGIF && gap(atTimeline: CMTimeGetSeconds(currentTime)) != nil
  }

  /// True when a timeline time sits over a piece rather than a space. Effect tracks
  /// are independent from clip identity, so inserted clips are valid hosts too.
  func isPlayableMaterial(atSequence t: TimeInterval) -> Bool {
    sourceContext(atSequence: t) != nil
  }

  /// True when at least one enabled speed segment changes playback rate.
  var hasSpeedSegments: Bool {
    speedSegments.contains { $0.isEnabled && $0.rate != 1.0 }
  }

  /// Final exported length: the sequence with speed scaling applied.
  var effectiveOutputDuration: CMTime {
    if isGIF { return trimmedDuration }
    return CMTime(seconds: sequenceMap.outputDuration, preferredTimescale: 600)
  }

  // MARK: - Audio Control

  @Published var isMuted: Bool = false {
    didSet {
      player.isMuted = isMuted
    }
  }

  private var initialIsMuted: Bool = false

  // MARK: - Sounds (video projects)

  /// The project this editor edits, when it was opened from one. Its sounds
  /// live on the Sounds lane; the edit is saved into the project.
  let project: VideoEditorProject?

  /// Sound effects and music, each at its own time (see `VideoEditorSoundClip`).
  @Published var soundClips: [VideoEditorSoundClip] = [] {
    didSet {
      guard soundClips != oldValue else { return }
      if let selectedSoundId, !soundClips.contains(where: { $0.id == selectedSoundId }) {
        self.selectedSoundId = nil
      }
      let liveIDs = Set(soundClips.map(\.id))
      if !selectedSoundIds.isSubset(of: liveIDs) {
        selectedSoundIds = selectedSoundIds.intersection(liveIDs)
      }
      if let inspectedSoundId, !liveIDs.contains(inspectedSoundId) {
        self.inspectedSoundId = nil
      }
      updateHasUnsavedChanges()
      refreshSoundRenders()
      if Self.soundLayoutSignature(soundClips) != Self.soundLayoutSignature(oldValue) {
        scheduleSpeedPreviewRebuild()
      } else {
        // Volume, mute and fades are mix parameters: no new composition.
        syncPlayerAudioWithExportSettings()
      }
    }
  }

  /// The sound clicked last (the inspector's and Replace's sound).
  @Published var selectedSoundId: String?
  /// Every selected sound (⇧/⌘-click adds); volume and ⌫ act on all of them.
  @Published var selectedSoundIds: Set<String> = []
  /// The sound whose inspector popover is open on its block.
  @Published var inspectedSoundId: String?
  /// Sounds moving under a drag: every lane draws them shifted by `delta`
  /// until the drop, so a selection spread over two lanes moves as one.
  @Published var soundDragPreview: VideoEditorSoundDragPreview?
  /// ⌘C on sounds: the copies, each with its start relative to the first.
  var soundClipboard: [VideoEditorSoundClipboardItem] = []

  // MARK: Recording on the timeline (VideoEditorState+Recording)

  /// The recording panel (REC in the track gutter): record, and the Audio
  /// Producer for the take.
  @Published var isRecordPanelOpen = false
  /// The armed track: the voice, or an effect track for foley.
  @Published var recordTarget: String = VideoEditorSoundTrack.voiceID
  /// The preset the next take is cleaned with (nil: the kind's default).
  @Published var recordPreset: VideoEditorTakeProcessor.Preset?
  @Published var recordUsesCountdown = true
  @Published var recordPlaysSound = true
  @Published var recordingSession: VideoEditorRecordingSession?
  /// One line under the Record button: an error, or what just happened.
  @Published var recordStatus: String?
  /// The take shown in the Audio Producer.
  @Published var producerSoundId: String?
  /// Takes being cleaned again.
  @Published var processingTakeIDs: Set<String> = []
  var recordingEngine: AVAudioEngine?
  var recordingSamples: [Float] = []
  var recordingFirstHostTime: UInt64?
  var recordingTimer: Timer?
  /// The preview plays silent (recording without the video's sound).
  var isPreviewSilenced = false {
    didSet { player.volume = isPreviewSilenced ? 0 : 1 }
  }
  /// The sound library sheet, when open (add at the playhead, or replace).
  @Published var soundLibraryRequest: VideoEditorSoundLibraryRequest?
  /// The Sounds and Music lanes' level and mute (their headers).
  @Published var laneMix: VideoEditorLaneMix = .default {
    didSet {
      guard laneMix != oldValue else { return }
      updateHasUnsavedChanges()
      syncPlayerAudioWithExportSettings()
    }
  }
  private var initialLaneMix: VideoEditorLaneMix = .default

  /// The sound effects' lane level, 0…1.
  var soundsLevel: Double {
    laneMix.soundsLevel
  }
  /// Sounds rendered with their preset/boost, by clip id.
  @Published var renderedSounds: [String: VideoEditorRenderedSound] = [:]
  @Published var renderingSoundIDs: Set<String> = []
  var soundRenderTasks: [String: (key: String, task: Task<Void, Never>)] = [:]
  /// Where the preview composition put each sound, for its audio mix.
  private var previewSoundLayout = VideoEditorSoundComposer.Layout()
  private var initialSoundClips: [VideoEditorSoundClip] = []
  /// Coalesces slider drags into one undo entry.
  private var lastSoundEdit: (key: String, at: TimeInterval)?
  /// Plays one sound on its own (the inspector's Play).
  var soundAuditionPlayer: AVAudioPlayer?
  /// Re-mixes when the recording's waveform arrives (music ducks under it).
  var duckingPeaksCancellable: AnyCancellable?

  /// Sync player preview audio with export audio mode and custom volume settings.
  func syncPlayerAudioWithExportSettings() {
    let shouldMute = exportSettings.audioMode == .mute
    if isMuted != shouldMute {
      isMuted = shouldMute
    } else {
      player.isMuted = shouldMute
    }

    // The sounds ride the preview composition on their own tracks.
    let soundLayout = player.currentItem === speedPreviewItem && speedPreviewItem != nil
      ? previewSoundLayout
      : VideoEditorSoundComposer.Layout()

    guard exportSettings.audioMode == .custom else {
      player.volume = isPreviewSilenced ? 0 : 1.0
      player.currentItem?.audioMix = VideoEditorSoundComposer.audioMix(
        base: nil,
        layout: soundLayout,
        gains: soundGains
      )
      return
    }

    player.volume = isPreviewSilenced ? 0 : 1.0
    let settingsSnapshot = exportSettings
    let audioTrackRolesSnapshot = audioTrackRoles
    let itemSnapshot = player.currentItem
    let assetSnapshot = itemSnapshot?.asset ?? asset
    Task { @MainActor [weak self] in
      do {
        let audioTracks = try await assetSnapshot.loadTracks(withMediaType: .audio)
          .filter { !soundLayout.trackIDs.contains($0.trackID) }
        guard let self,
              player.currentItem === itemSnapshot,
              exportSettings == settingsSnapshot,
              exportSettings.audioMode == .custom
        else { return }

        player.currentItem?.audioMix = VideoEditorSoundComposer.audioMix(
          base: VideoEditorAudioMixFactory.makeAudioMix(
            for: audioTracks,
            settings: settingsSnapshot,
            roles: audioTrackRolesSnapshot
          ),
          layout: soundLayout,
          gains: soundGains
        )
      } catch {
        DiagnosticLogger.shared.logError(.editor, error, "Preview audio mix failed")
      }
    }
  }

  // MARK: - Frame Thumbnails

  @Published private(set) var frameThumbnails: [NSImage] = []
  @Published private(set) var isExtractingFrames: Bool = false

  // MARK: - Zoom Segments

  @Published var zoomSegments: [ZoomSegment] = [] {
    didSet {
      guard zoomSegments != oldValue else { return }
      rebuildAutoFocusPaths(for: zoomSegments)
      updateHasUnsavedChanges()
    }
  }
  @Published var selectedZoomId: UUID? = nil
  @Published var isZoomTrackVisible: Bool = true
  @Published var isSpeedTrackVisible: Bool = true
  @Published var isVideoInfoSidebarVisible: Bool = false
  @Published var isLeftSidebarVisible: Bool = false
  /// Which configuration the collapsed left rail currently expands.
  @Published var leftSidebarPanel: VideoEditorLeftSidebarPanel = .background
  @Published var zoomTransitionDuration: TimeInterval = ZoomCalculator.defaultTransitionDuration {
    didSet {
      let clamped = ZoomCalculator.clampTransitionDuration(zoomTransitionDuration)
      if abs(clamped - zoomTransitionDuration) > 0.0001 {
        zoomTransitionDuration = clamped
        return
      }

      UserDefaults.standard.set(clamped, forKey: PreferencesKeys.videoEditorZoomTransitionDuration)
    }
  }

  // MARK: - Auto Focus

  @Published private(set) var recordingMetadata: RecordingMetadata?
  @Published private(set) var autoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:]

  // MARK: - GIF Metadata

  @Published private(set) var gifFrameCount: Int = 0
  @Published private(set) var gifDuration: Double = 0

  // MARK: - Background Settings

  @Published var backgroundStyle: BackgroundStyle = .none {
    didSet {
      handleBackgroundStyleChange()
    }
  }

  @Published var backgroundPadding: CGFloat = 0

  // MARK: - Cached Background Images (Performance Optimization)

  /// Cached background image for performance (avoids disk reads during render)
  @Published private(set) var cachedBackgroundImage: NSImage?

  /// Cached pre-computed blurred image (avoids real-time blur)
  @Published private(set) var cachedBlurredImage: NSImage?

  /// Track URL being loaded to prevent race conditions
  private var loadingBackgroundURL: URL?
  @Published var backgroundShadowIntensity: CGFloat = 0
  @Published var backgroundCornerRadius: CGFloat = 0
  @Published var backgroundAlignment: ImageAlignment = .center
  @Published var backgroundAspectRatio: AspectRatioOption = .auto

  // MARK: - Export State

  @Published var isExporting: Bool = false
  @Published var exportProgress: Float = 0
  @Published var exportStatusMessage: String = "Preparing..."
  @Published var progressOperation: VideoEditorProgressOperation = .exportVideo

  // MARK: - Export Settings

  @Published var exportSettings: ExportSettings = .init()
  @Published private(set) var estimatedFileSize: Int64 = 0

  // MARK: - Unsaved Changes

  @Published var hasUnsavedChanges: Bool = false
  private var initialZoomSegments: [ZoomSegment] = []
  private var initialSpeedSegments: [SpeedSegment] = []
  private var initialClips: [TimelineClip] = []
  private var initialBackgroundStyle: BackgroundStyle = .none
  private var initialBackgroundPadding: CGFloat = 0
  private var initialBackgroundShadowIntensity: CGFloat = 0
  private var initialBackgroundCornerRadius: CGFloat = 0
  private var initialExportSettings: ExportSettings = .init()

  @Published var quickAccessItemId: UUID?

  // MARK: - Undo/Redo

  @Published private(set) var canUndo: Bool = false
  @Published private(set) var canRedo: Bool = false
  private var undoStack: [EditorAction] = []
  private var redoStack: [EditorAction] = []
  private let maxUndoStackSize = 50
  private var isUndoingOrRedoing: Bool = false

  // MARK: - Rename State

  @Published var isRenamingFile: Bool = false

  // MARK: - Private

  private var timeObserver: Any?
  private var timeObserverGeneration = 0
  private var lastTimeObserverUpdate: TimeInterval = 0
  private var previewRateController: VideoEditorPreviewRateController?
  private var endObserver: NSObjectProtocol?
  private var cancellables = Set<AnyCancellable>()
  private var autoFocusPathInputs: [UUID: AutoFocusPathInput] = [:]
  private let autoFocusWorker = VideoEditorAutoFocusWorker()
  private var autoFocusBuildTask: Task<Void, Never>?
  private var autoFocusRequestRevision: UInt64 = 0
  private var metadataRevision = UUID()
  private var zoomEditOriginals: [UUID: ZoomSegment] = [:]
  private var speedEditOriginals: [UUID: SpeedSegment] = [:]
  /// Undo can finish a model transaction while SwiftUI still owns its gesture.
  /// Ignore that gesture's remaining ticks until its real end callback arrives.
  private var interruptedZoomEdits = Set<UUID>()
  private var interruptedSpeedEdits = Set<UUID>()
  private var estimateTask: Task<Void, Never>?
  private var sourceSizeTask: Task<Int64?, Never>?
  private var cachedSourceFileSize: Int64?
  private var estimateRevision: UInt64 = 0
  private(set) var isPerformanceWorkClosed = false
  private let restoredSessionData: VideoEditorSessionData?
  private var didRestoreSession = false

  // MARK: - Computed Properties

  var trimmedDuration: CMTime {
    CMTimeSubtract(trimEnd, trimStart)
  }

  var hasMouseTrackingData: Bool {
    !(recordingMetadata?.mouseSamples.isEmpty ?? true)
  }

  var autoZoomSegmentCount: Int {
    zoomSegments.filter(\.isAutoMode).count
  }

  var hasAutoZoomSegments: Bool {
    autoZoomSegmentCount > 0
  }

  var currentTime: CMTime {
    playbackState.currentTime
  }

  var isPlaying: Bool {
    playbackState.isPlaying
  }

  var isScrubbing: Bool {
    playbackState.isScrubbing
  }

  var isAutoZoomActiveAtCurrentTime: Bool {
    activeZoomSegment(atTimeline: CMTimeGetSeconds(currentTime))?.isAutoMode == true
  }

  /// What the window shows: a project's title, else the file's name.
  var displayTitle: String {
    project?.record.title ?? filename
  }

  var filename: String {
    sourceURL.lastPathComponent
  }

  var fileExtension: String {
    sourceURL.pathExtension.lowercased()
  }

  /// Whether the source file is an animated GIF
  var isGIF: Bool {
    fileExtension == "gif"
  }

  /// Why this video edit can't be saved as a GIF right now (no picture, or longer
  /// than the GIF limit), or nil when it can. Not used for GIF captures.
  var gifUnavailability: VideoEditorGIFOutput.Unavailability? {
    VideoEditorGIFOutput.unavailability(
      hasVideoTrack: hasVideoTrack,
      outputDuration: CMTimeGetSeconds(effectiveOutputDuration)
    )
  }

  /// A video edit headed for a GIF (not a GIF capture being resized).
  var isMakingGIF: Bool {
    !isGIF && exportSettings.format.isGIF
  }

  /// What the rendered video's frame measures: the output size plus the background.
  var outputCanvasSize: CGSize {
    let size = exportSettings.exportSize(from: naturalSize)
    let padding = backgroundStyle != .none ? backgroundPadding * 2 : 0
    return CGSize(width: size.width + padding, height: size.height + padding)
  }

  var formattedDuration: String {
    formatTime(duration)
  }

  var formattedCurrentTime: String {
    formatTime(currentTime)
  }

  /// Length that will be exported, before speed. For video this is the playable
  /// sequence, so a piece cut out of the middle shortens it too — the primary
  /// in/out span alone would still read as the whole recording.
  var formattedTrimmedDuration: String {
    if isGIF { return formatTime(trimmedDuration) }
    return formatTime(CMTime(seconds: sequenceDuration, preferredTimescale: 600))
  }

  /// Final output length after trim + speed scaling. Differs from trimmed duration only when
  /// speed segments are active.
  var formattedOutputDuration: String {
    formatTime(effectiveOutputDuration)
  }

  var resolutionString: String {
    guard naturalSize.width > 0, naturalSize.height > 0 else { return "—" }
    return "\(Int(naturalSize.width)) × \(Int(naturalSize.height))"
  }

  var aspectRatioString: String {
    guard naturalSize.width > 0, naturalSize.height > 0 else { return "—" }
    let gcdValue = gcd(Int(naturalSize.width), Int(naturalSize.height))
    let w = Int(naturalSize.width) / gcdValue
    let h = Int(naturalSize.height) / gcdValue
    return "\(w):\(h)"
  }

  var fileSizeString: String {
    let size: Int64? = SandboxFileAccessManager.shared.withScopedAccess(to: sourceURL) {
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path),
            let size = attrs[.size] as? Int64
      else { return nil }
      return size
    }
    guard let size else { return "—" }
    return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
  }

  var fileCreationDate: Date? {
    SandboxFileAccessManager.shared.withScopedAccess(to: sourceURL) {
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path) else {
        return nil
      }
      return attrs[.creationDate] as? Date
    }
  }

  var fileModificationDate: Date? {
    SandboxFileAccessManager.shared.withScopedAccess(to: sourceURL) {
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: sourceURL.path) else {
        return nil
      }
      return attrs[.modificationDate] as? Date
    }
  }

  private func gcd(_ a: Int, _ b: Int) -> Int {
    b == 0 ? a : gcd(b, a % b)
  }

  // MARK: - Initialization

  init(
    url: URL,
    originalURL: URL? = nil,
    sessionData: VideoEditorSessionData? = nil,
    project: VideoEditorProject? = nil
  ) {
    let initialMetadata = sessionData?.recordingMetadata
      ?? Self.loadRecordingMetadata(for: url, originalURL: originalURL)
      ?? project?.cursorMetadata()
    let editorAssetURL = sessionData?.sourceSnapshotURL
      ?? Self.editorAssetURL(for: url, metadata: initialMetadata)

    sourceURL = url
    self.originalURL = originalURL ?? url
    assetURL = editorAssetURL
    restoredSessionData = sessionData
    self.project = project
    // A saved recipe carries its sounds; a project opened for the first time
    // starts from the sounds it was imported with.
    let initialSounds = sessionData?.soundClips ?? project?.record.currentSounds ?? []
    soundClips = initialSounds
    initialSoundClips = initialSounds
    let initialMix = sessionData?.laneMix ?? .default
    laneMix = initialMix
    initialLaneMix = initialMix
    asset = AVAsset(url: editorAssetURL)
    let item = AVPlayerItem(asset: asset)
    primaryPlayerItem = item
    player = AVPlayer(playerItem: item)
    previewRateController = VideoEditorPreviewRateController(player: player)
    zoomTransitionDuration = Self.loadZoomTransitionDuration()
    recordingMetadata = initialMetadata

    setupTimeObserver()
    setupEndObserver()
    setupChangeTracking()
  }

  private static func loadRecordingMetadata(for url: URL, originalURL: URL?) -> RecordingMetadata? {
    let candidateURLs = [url, originalURL].compactMap { $0 }
      .reduce(into: [URL]()) { urls, url in
        guard !urls.contains(url) else { return }
        urls.append(url)
      }

    return candidateURLs.lazy.compactMap { RecordingMetadataStore.load(for: $0) }.first
  }

  static func editorAssetURL(for url: URL, metadata: RecordingMetadata?) -> URL {
    guard
      let audioSourceURL = metadata?.audioSourceURL,
      FileManager.default.fileExists(atPath: audioSourceURL.path)
    else {
      return url
    }

    return audioSourceURL
  }

  static func audioTrackRoles(for audioTracks: [AVAssetTrack],
                              metadata: RecordingMetadata?) -> [VideoEditorAudioTrackRole] {
    let count = audioTracks.count
    guard count > 0 else { return [] }

    if let metadata,
       metadata.audioSourceURL != nil,
       !metadata.audioSourceTracks.isEmpty {
      let rolesByTrackID = Dictionary(
        uniqueKeysWithValues: metadata.audioSourceTracks.map { ($0.trackID, $0.role) }
      )
      let resolvedRoles = audioTracks.compactMap { track in
        rolesByTrackID[Int(track.trackID)].map(Self.videoEditorAudioTrackRole)
      }
      if resolvedRoles.count == count {
        return resolvedRoles
      }
    }

    if let metadata,
       metadata.audioSourceURL != nil,
       metadata.audioSourceTrackRoles.count == count {
      return metadata.audioSourceTrackRoles.map(Self.videoEditorAudioTrackRole)
    }

    return VideoEditorAudioTrackRole.roles(forAudioTrackCount: count)
  }

  static func audioTrackRoles(forAudioTrackCount count: Int,
                              metadata: RecordingMetadata?) -> [VideoEditorAudioTrackRole] {
    if let metadata,
       metadata.audioSourceURL != nil,
       metadata.audioSourceTrackRoles.count == count {
      return metadata.audioSourceTrackRoles.map(videoEditorAudioTrackRole)
    }

    return VideoEditorAudioTrackRole.roles(forAudioTrackCount: count)
  }

  private static func videoEditorAudioTrackRole(_ role: RecordingAudioSourceTrackRole) -> VideoEditorAudioTrackRole {
    switch role {
    case .systemAudio:
      .systemAudio
    case .microphone:
      .microphone
    }
  }

  deinit {
    speedPreviewBuildTask?.cancel()
    autoFocusBuildTask?.cancel()
    mappedAutoFocusBuildTask?.cancel()
    estimateTask?.cancel()
    sourceSizeTask?.cancel()
    previewRateController?.invalidate()
    if let observer = timeObserver {
      player.removeTimeObserver(observer)
    }
    if let observer = endObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    cancellables.removeAll()
  }

  // MARK: - Metadata Loading

  func loadMetadata() async {
    loadRecordingMetadata()

    // GIF files can't be loaded by AVAsset — use GIFResizer metadata
    if isGIF {
      if let metadata = GIFResizer.metadata(for: editingSourceURL) {
        naturalSize = metadata.size
        gifFrameCount = metadata.frameCount
        gifDuration = metadata.duration
        DiagnosticLogger.shared.log(
          .info,
          .editor,
          "GIF metadata loaded",
          context: [
            "size": "\(Int(metadata.size.width))x\(Int(metadata.size.height))",
            "frames": "\(metadata.frameCount)",
          ]
        )
      } else if let image = SandboxFileAccessManager.shared.withScopedAccess(to: editingSourceURL, {
        NSImage(contentsOf: editingSourceURL)
      }) {
        naturalSize = CGSize(
          width: image.representations.first?.pixelsWide ?? Int(image.size.width),
          height: image.representations.first?.pixelsHigh ?? Int(image.size.height)
        )
      }
      _ = restoreSessionIfNeeded()
      return
    }

    do {
      let loadedDuration = try await asset.load(.duration)
      duration = loadedDuration

      let videoTrack = try await asset.loadTracks(withMediaType: .video).first
      hasVideoTrack = videoTrack != nil
      if let track = videoTrack {
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        if nominalFrameRate > 0 { frameRate = Double(nominalFrameRate) }
        // Apply transform to get correct orientation
        let transformedSize = size.applying(transform)
        naturalSize = CGSize(
          width: abs(transformedSize.width),
          height: abs(transformedSize.height)
        )
      }
      let audioTracks = try await asset.loadTracks(withMediaType: .audio)
      let audioTrackCount = audioTracks.count
      audioTrackRoles = Self.audioTrackRoles(for: audioTracks, metadata: recordingMetadata)
      if !restoreSessionIfNeeded(primaryDuration: CMTimeGetSeconds(loadedDuration)) {
        // Seed the sequence with one clip spanning the whole recording.
        let seed = TimelineClip(
          source: .primary,
          sourceDuration: CMTimeGetSeconds(loadedDuration),
          timelineStart: 0
        )
        clips = [seed]
        initialClips = clips
        selectedClipId = seed.id
        activeClipId = seed.id
        activeItemSource = .primary
        seedAutomaticCamera(duration: CMTimeGetSeconds(loadedDuration))
      }
      DiagnosticLogger.shared.log(.info, .editor, "Video metadata loaded", context: [
        "duration": String(format: "%.1fs", CMTimeGetSeconds(loadedDuration)),
        "size": "\(Int(naturalSize.width))x\(Int(naturalSize.height))",
        "audioTracks": "\(audioTrackCount)",
        "audioTrackRoles": audioTrackRoles.map(\.id).joined(separator: ","),
      ])
      // Calculate initial file size estimate after metadata loads
      recalculateEstimatedFileSize()
      refreshSoundRenders()
      observeDuckingWaveforms()
      if !soundClips.isEmpty {
        scheduleSpeedPreviewRebuild(immediate: true)
      }
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Failed to load video metadata")
      print("Failed to load video metadata: \(error)")
    }
  }

  /// Restore the non-destructive recipe after the master asset has loaded its
  /// duration. The current `sourceURL` remains the visible/replacement target;
  /// `asset` is already backed by the session's private source snapshot.
  @discardableResult
  private func restoreSessionIfNeeded(primaryDuration: TimeInterval? = nil) -> Bool {
    guard !didRestoreSession else {
      return restoredSessionData != nil && (!clips.isEmpty || isGIF)
    }
    didRestoreSession = true

    guard let sessionData = restoredSessionData else { return false }

    if !isGIF {
      guard let primaryDuration,
            primaryDuration.isFinite,
            primaryDuration > 0,
            !sessionData.clips.isEmpty,
            sessionData.clips.allSatisfy({ isRestorableClip($0, primaryDuration: primaryDuration) })
      else {
        DiagnosticLogger.shared.log(
          .warning,
          .editor,
          "Video Editor session ignored; timeline source validation failed"
        )
        return false
      }

      // Recipes saved before pieces had positions decode without them and open
      // contiguous; write the positions out so every edit starts from explicit ones.
      clips = TimelineSequence.positioned(sessionData.clips)
      let structuralDuration = TimelineSequence.duration(clips)
      zoomSegments = sessionData.zoomSegments.compactMap { segment in
        guard segment.startTime.isFinite,
              segment.duration.isFinite,
              segment.startTime < structuralDuration
        else {
          return nil
        }
        return segment.clamped(to: structuralDuration)
      }
      speedSegments = sessionData.speedSegments.compactMap { segment in
        guard segment.startTime.isFinite,
              segment.duration.isFinite,
              segment.startTime < structuralDuration
        else {
          return nil
        }
        return segment.clamped(to: structuralDuration)
      }
      selectedClipId = clips.first?.id
      activeClipId = clips.first?.id
      activeItemSource = clips.first?.source
    } else {
      zoomSegments = []
      speedSegments = []
    }

    backgroundStyle = sessionData.backgroundStyle
    backgroundPadding = sessionData.backgroundPadding
    backgroundShadowIntensity = sessionData.backgroundShadowIntensity
    backgroundCornerRadius = sessionData.backgroundCornerRadius
    backgroundAlignment = sessionData.backgroundAlignment
    backgroundAspectRatio = sessionData.backgroundAspectRatio
    exportSettings = sessionData.exportSettings
    isMuted = sessionData.isMuted
    rebuildAutoFocusPaths(for: zoomSegments)

    // Restored values are the new clean baseline. A later user change should
    // produce the normal unsaved-document state and a new session snapshot.
    markAsSaved()
    updateClipActionAvailability()
    syncPlayerAudioWithExportSettings()
    recalculateEstimatedFileSize()

    DiagnosticLogger.shared.log(.info, .editor, "Video Editor session restored", context: [
      "clips": "\(clips.count)",
      "zooms": "\(zoomSegments.count)",
      "speeds": "\(speedSegments.count)",
    ])
    return true
  }

  private func isRestorableClip(
    _ clip: TimelineClip,
    primaryDuration: TimeInterval
  ) -> Bool {
    let values = [
      clip.sourceDuration,
      clip.sourceStart,
      clip.sourceEnd,
      clip.timelineStart ?? 0,
    ]
    guard values.allSatisfy(\.isFinite),
          clip.sourceDuration > 0,
          clip.sourceStart >= 0,
          clip.sourceStart < clip.sourceEnd,
          (clip.timelineStart ?? 0) >= 0,
          clip.sourceEnd <= clip.sourceDuration + 0.05,
          clip.duration >= TimelineClip.minDuration - 0.0001
    else {
      return false
    }

    switch clip.source {
    case .primary:
      return abs(clip.sourceDuration - primaryDuration) <= 0.05
    case .file(let url):
      return FileManager.default.fileExists(atPath: url.path)
    }
  }

  // MARK: - Playback Control

  /// Source asset currently loaded into the player, so clips cut from the same
  /// asset do not force a reload at every boundary.
  private var activeItemSource: TimelineClip.Source?
  /// Clip currently feeding the player, so a tick knows which placement it is in.
  private var activeClipId: UUID?
  /// Token for the latest user/internal seek, used to ignore stale item-time ticks.
  private var internalSeekToken: UUID?
  /// True while a handoff seek into the next clip is still completing. Ticks and
  /// item-end notifications delivered in that window still reflect the previous
  /// clip's position, so they must be dropped instead of acted on.
  private var handoffSeekInFlight = false
  /// Identifies the active handoff so a newer user seek can supersede it safely.
  private var handoffSeekToken: UUID?
  /// Speed preview uses the same scaled media timeline as export, played at 1x.
  /// This avoids AVPlayer's delayed rate change skipping frames after a fast span.
  private var speedPreviewItem: AVPlayerItem?
  private var speedPreviewIsPreparing = false
  private var speedPreviewBuildFailed = false
  private var speedPreviewRevision = 0
  private var speedPreviewBuildTask: Task<Void, Never>?
  private var speedTrackDragInProgress = false
  private var speedTrackDragDidChange = false
  /// Scrub chase: a seek is landing, and where to go once it has.
  private var scrubChaseInFlight = false
  private var scrubChaseTarget: TimeInterval?
  /// Pre-drag snapshot for clip trim gestures (one undo entry per gesture).
  private var clipTrimOriginal: TimelineClip?
  private let primaryPlayerItem: AVPlayerItem

  func play() {
    if speedPreviewBuildFailed {
      // A transient source/read error should not leave Play disabled forever.
      playbackState.setPlaying(true)
      scheduleSpeedPreviewRebuild()
      return
    }
    var waitingForSeek = speedPreviewIsPreparing || internalSeekToken != nil || handoffSeekInFlight
    if !speedPreviewIsPreparing,
       internalSeekToken == nil,
       !handoffSeekInFlight,
       !isGIF {
      // A rewind whose zero-tolerance seek did not land leaves the transport
      // parked at the item end (or past the last active out-point) while the
      // playhead claims 0. Playing from there would immediately hit the end and
      // rewind again — the reported "stuck at start" loop. Re-anchor the
      // transport to the playhead's claimed position instead of trusting the
      // item's parked position.
      let playableEnd = placements.last?.end ?? CMTimeGetSeconds(timelineDuration)
      if let playerTime = currentPlayerTimelineTime() {
        let parkedAtSequenceEnd = playerTime.seconds.isFinite
          && abs(playerTime.seconds - playableEnd) <= 0.1
          && abs(playerTime.seconds - CMTimeGetSeconds(playbackState.currentTime)) > 0.05
        if parkedAtSequenceEnd {
          waitingForSeek = true
          let claimedTime = normalizedTimelineTime(playbackState.currentTime)
          playbackState.setCurrentTime(claimedTime)
          seekPlayerInternally(to: CMTimeGetSeconds(claimedTime))
        } else {
          playbackState.setCurrentTime(playerTime)
        }
      } else {
        waitingForSeek = true
        let claimedTime = normalizedTimelineTime(playbackState.currentTime)
        playbackState.setCurrentTime(claimedTime)
        seekPlayerInternally(to: CMTimeGetSeconds(claimedTime))
      }
    }
    let playableTime = normalizedTimelineTime(currentTime)
    if CMTimeCompare(playableTime, currentTime) != 0 {
      playbackState.setCurrentTime(playableTime)
      seekPlayerInternally(to: CMTimeGetSeconds(playableTime))
    }
    // Preserve pitch when playing speed-scaled regions (matches export's .spectral choice).
    player.currentItem?.audioTimePitchAlgorithm = .spectral
    // Persist the requested rate as AVPlayer's resume/default rate and explicitly start
    // playback. Assigning only `rate` is transient: a later `play()`/item handoff can
    // restore AVPlayer's default 1x rate and silently lose the speed effect.
    playbackState.setPlaying(true)
    if waitingForSeek {
      if !speedPreviewIsPreparing {
        previewRateController?.setPlaybackIntent(true)
      }
      return
    }
    applyPreviewRate(speedPreviewItem == nil ? currentPreviewRate(at: currentTime) : 1,
                     startPlayback: true)
    refreshPreviewRateSchedule()
  }

  /// Playback rate for the speed segment under a timeline time. Segments are
  /// authored on the timeline itself, the axis preview and export share.
  func currentPreviewRate(at time: CMTime) -> Float {
    guard hasSpeedSegments else { return 1.0 }
    return Float(sequenceMap.rate(atSequence: CMTimeGetSeconds(time)))
  }

  private func currentPlayerTimelineTime() -> CMTime? {
    if speedPreviewItem === player.currentItem {
      let time = player.currentTime()
      guard time.isNumeric else { return nil }
      return timelineTime(atPreviewOutput: CMTimeGetSeconds(time))
    }
    guard let placement = placementForClip(activeClipId) else { return nil }
    let time = player.currentTime()
    guard time.isNumeric else { return nil }
    let sourceTime = CMTimeGetSeconds(time)
    guard sourceTime >= placement.clip.sourceStart - 0.05,
          sourceTime <= placement.clip.sourceEnd + 0.01
    else { return nil }
    return CMTime(
      seconds: placement.sequenceTime(atSource: sourceTime),
      preferredTimescale: 600
    )
  }

  /// Pause without republishing the parked position to the playhead. Rewinds call
  /// this because the player is still parked at the item end — publishing that
  /// position would flash the playhead at the end right before the rewind lands.
  private func pauseAtPendingPosition() {
    previewRateController?.setPlaybackIntent(false)
    player.pause()
    playbackState.setPlaying(false)
  }

  func pause() {
    previewRateController?.setPlaybackIntent(false)
    player.pause()
    if !speedPreviewIsPreparing,
       internalSeekToken == nil,
       !handoffSeekInFlight,
       let playerTime = currentPlayerTimelineTime() {
      playbackState.setCurrentTime(playerTime)
    }
    playbackState.setPlaying(false)
  }

  func togglePlayback() {
    // Space while recording stops and keeps the take.
    if recordingSession != nil {
      toggleRecording()
      return
    }
    if isPlaying {
      pause()
    } else {
      play()
    }
  }

  func toggleMute() {
    let oldValue = isMuted
    isMuted.toggle()
    recordAction(.toggleMute(old: oldValue, new: isMuted))
  }

  /// Seek to a timeline time. Spaces are addressable: they play as black.
  func seek(to time: CMTime) {
    let clampedTime = normalizedTimelineTime(time)
    playbackState.setCurrentTime(clampedTime)
    seekPlayerInternally(to: CMTimeGetSeconds(clampedTime))
    updateClipActionAvailability()
  }

  func stepTimeline(by seconds: Double) {
    let step = CMTime(seconds: seconds, preferredTimescale: 600)
    let steppedTime = CMTimeAdd(currentTime, step)
    let clampedTime = normalizedTimelineTime(steppedTime)
    playbackState.setCurrentTime(clampedTime)
    seekPlayerInternally(to: CMTimeGetSeconds(clampedTime))
    updateClipActionAvailability()
  }

  // MARK: - Scrubbing

  func startScrubbing() {
    playbackState.setScrubbing(true)
    pause()
  }

  /// Scrubbing follows the timeline, spaces included.
  ///
  /// While a scrub gesture is live the picture "chases" the pointer: one exact
  /// seek at a time, and when it lands the latest position is sought next. A
  /// new exact seek per drag tick cancelled the one before, so on long-GOP
  /// recordings no seek ever finished and the frame froze until release.
  func scrub(to time: CMTime) {
    let clampedTime = normalizedTimelineTime(time)
    playbackState.setCurrentTime(clampedTime)
    if playbackState.isScrubbing {
      chaseScrub(to: CMTimeGetSeconds(clampedTime))
    } else {
      seekPlayerInternally(to: CMTimeGetSeconds(clampedTime))
    }
    updateClipActionAvailability()
  }

  func endScrubbing() {
    playbackState.setScrubbing(false)
    scrubChaseTarget = nil
    // Land exactly where the gesture ended, through the normal seek path.
    seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
  }

  private func chaseScrub(to sequenceSeconds: TimeInterval) {
    guard !speedPreviewIsPreparing else { return }
    if scrubChaseInFlight {
      scrubChaseTarget = sequenceSeconds
      return
    }
    let itemTime: TimeInterval
    if speedPreviewItem === player.currentItem {
      guard let output = previewOutputTime(atTimeline: sequenceSeconds) else { return }
      itemTime = output
    } else if let context = sourceContext(atSequence: sequenceSeconds) {
      activeClipId = context.clip.id
      activateItemIfNeeded(for: context.clip)
      itemTime = context.sourceTime
    } else {
      return
    }
    scrubChaseInFlight = true
    internalSeekToken = nil
    player.seek(
      to: CMTime(seconds: itemTime, preferredTimescale: 600),
      toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        scrubChaseInFlight = false
        if let next = scrubChaseTarget, playbackState.isScrubbing {
          scrubChaseTarget = nil
          chaseScrub(to: next)
        }
      }
    }
  }

  // MARK: - Player Item Management (clip sequence)

  /// The preview plays one composition (the export's own media timeline) whenever
  /// the per-clip item handoff cannot express the edit: speed blocks scale time, and
  /// spaces need black and silence for their length.
  private var needsCompositionPreview: Bool {
    hasSpeedSegments || hasGaps || !soundClips.isEmpty
  }

  /// Rebuild the preview media timeline when clips or speed blocks change. The
  /// player stays parked until the current revision is ready; a superseded build
  /// cannot install an old speed map over a newer edit.
  private func scheduleSpeedPreviewRebuild(immediate: Bool = false) {
    guard !isPerformanceWorkClosed else { return }
    if speedTrackDragInProgress && speedTrackDragDidChange {
      return
    }
    let debounceBuild = !immediate && (speedPreviewIsPreparing || speedPreviewItem != nil)
    speedPreviewRevision += 1
    let revision = speedPreviewRevision
    speedPreviewBuildTask?.cancel()
    speedPreviewBuildTask = nil
    speedPreviewBuildFailed = false

    guard !isGIF, needsCompositionPreview, !clips.isEmpty else {
      speedPreviewIsPreparing = false
      if speedPreviewItem != nil {
        speedPreviewItem = nil
        activeItemSource = nil
        seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
      } else {
        refreshPreviewRateSchedule()
      }
      return
    }

    speedPreviewIsPreparing = true
    previewRateController?.setPlaybackIntent(false)
    previewRateController?.setEnabled(false)
    player.pause()
    internalSeekToken = nil
    handoffSeekToken = nil
    handoffSeekInFlight = false
    if speedTrackDragInProgress {
      speedTrackDragDidChange = true
      return
    }
    let clipsSnapshot = clips
    let mapSnapshot = sequenceMap
    let soundsSnapshot = soundPlacements()
    speedPreviewBuildTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        // Speed handles publish updates during a drag. Coalesce those revisions
        // into one composition so the UI does not rebuild media every frame.
        if debounceBuild {
          try await Task.sleep(nanoseconds: 120_000_000)
        }
        let (item, soundLayout) = try await makeSpeedPreviewItem(
          clips: clipsSnapshot,
          map: mapSnapshot,
          sounds: soundsSnapshot
        )
        guard !Task.isCancelled, speedPreviewRevision == revision else { return }
        speedPreviewItem = item
        previewSoundLayout = soundLayout
        speedPreviewIsPreparing = false
        activeItemSource = nil
        player.replaceCurrentItem(with: item)
        item.audioTimePitchAlgorithm = .spectral
        syncPlayerAudioWithExportSettings()
        seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
      } catch {
        guard speedPreviewRevision == revision else { return }
        speedPreviewIsPreparing = false
        speedPreviewBuildFailed = true
        playbackState.setPlaying(false)
        DiagnosticLogger.shared.logError(.editor, error, "Speed preview composition failed")
        speedPreviewItem = nil
        activeItemSource = nil
        seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
      }
    }
  }

  func beginSpeedTrackDrag() {
    guard !isPerformanceWorkClosed else { return }
    speedTrackDragInProgress = true
    speedTrackDragDidChange = false
  }

  func endSpeedTrackDrag() {
    guard !isPerformanceWorkClosed else { return }
    guard speedTrackDragInProgress else { return }
    speedTrackDragInProgress = false
    if speedTrackDragDidChange {
      speedTrackDragDidChange = false
      scheduleSpeedPreviewRebuild(immediate: true)
    }
  }

  private func makeSpeedPreviewItem(
    clips clipsSnapshot: [TimelineClip],
    map: TimelineSequenceMap,
    sounds: [VideoEditorSoundPlacement]
  ) async throws -> (AVPlayerItem, VideoEditorSoundComposer.Layout) {
    let composition = AVMutableComposition()
    guard let videoTrack = composition.addMutableTrack(
      withMediaType: .video,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ) else {
      throw NSError(domain: "VideoEditorSpeedPreview", code: 1)
    }

    let primaryVideo = try await asset.loadTracks(withMediaType: .video).first
    if let primaryVideo {
      videoTrack.preferredTransform = try await primaryVideo.load(.preferredTransform)
    }
    let placements = TimelineSequence.layout(clipsSnapshot)
    var cursor = CMTime.zero
    for placement in placements {
      try Task.checkCancellation()
      let clip = placement.clip
      // A space before the piece plays as black for its own length.
      cursor = Self.insertGap(into: videoTrack, before: placement, cursor: cursor)
      let range = CMTimeRange(
        start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
        duration: CMTime(seconds: clip.duration, preferredTimescale: 600)
      )
      let sourceTrack = if clip.isPrimary {
        primaryVideo
      } else {
        try await clipAsset(for: clip).loadTracks(withMediaType: .video).first
      }
      if let sourceTrack {
        try videoTrack.insertTimeRange(range, of: sourceTrack, at: cursor)
      } else {
        videoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: range.duration))
      }
      cursor = CMTimeAdd(cursor, range.duration)
    }
    Self.scalePreviewTrack(videoTrack, with: map)

    let primaryAudioTracks = try await asset.loadTracks(withMediaType: .audio)
    for lane in 0 ..< max(1, primaryAudioTracks.count) {
      try Task.checkCancellation()
      guard let audioTrack = composition.addMutableTrack(
        withMediaType: .audio,
        preferredTrackID: kCMPersistentTrackID_Invalid
      ) else { continue }
      cursor = .zero
      for placement in placements {
        let clip = placement.clip
        cursor = Self.insertGap(into: audioTrack, before: placement, cursor: cursor)
        let range = CMTimeRange(
          start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
          duration: CMTime(seconds: clip.duration, preferredTimescale: 600)
        )
        let sourceTrack: AVAssetTrack? = if clip.isPrimary {
          lane < primaryAudioTracks.count ? primaryAudioTracks[lane] : nil
        } else if lane == 0 {
          try await clipAsset(for: clip).loadTracks(withMediaType: .audio).first
        } else {
          nil
        }
        if let sourceTrack {
          try audioTrack.insertTimeRange(range, of: sourceTrack, at: cursor)
        } else {
          audioTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: range.duration))
        }
        cursor = CMTimeAdd(cursor, range.duration)
      }
      Self.scalePreviewTrack(audioTrack, with: map)
    }
    // Sounds go in after scaling, at output time, exactly as the export lays them.
    let soundLayout = try await VideoEditorSoundComposer.addSoundTracks(
      sounds,
      to: composition,
      outputDuration: map.outputDuration
    )
    return (AVPlayerItem(asset: composition), soundLayout)
  }

  /// Insert the space before `placement` (if any) as an empty range and return the
  /// cursor after it. Shared by preview and export so both lay the same timeline.
  nonisolated static func insertGap(
    into track: AVMutableCompositionTrack,
    before placement: TimelineSequence.Placement,
    cursor: CMTime
  ) -> CMTime {
    let start = CMTime(seconds: placement.start, preferredTimescale: 600)
    guard CMTimeCompare(start, cursor) > 0 else { return cursor }
    track.insertEmptyTimeRange(CMTimeRange(start: cursor, end: start))
    return start
  }

  private static func scalePreviewTrack(
    _ track: AVMutableCompositionTrack,
    with map: TimelineSequenceMap
  ) {
    for span in map.spans.reversed() where span.rate != 1 {
      track.scaleTimeRange(
        CMTimeRange(
          start: CMTime(seconds: span.seqStart, preferredTimescale: 600),
          duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)
        ),
        toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
      )
    }
  }

  private func timelineTime(atPreviewOutput output: TimeInterval) -> CMTime? {
    guard output.isFinite else { return nil }
    return CMTime(seconds: sequenceMap.toSequence(output), preferredTimescale: 600)
  }

  private func previewOutputTime(atTimeline timeline: TimeInterval) -> TimeInterval? {
    guard timeline.isFinite else { return nil }
    return sequenceMap.toOutput(timeline)
  }

  /// Zero tolerance at the exact media start is unreliable: recordings whose first
  /// frame PTS is not exactly 0 (common for ScreenCaptureKit captures) can reject
  /// the request silently, leaving the transport parked and the Play intent hung.
  /// The start of playback tolerates one frame; every other target stays frame-exact.
  static func seekToleranceBefore(for targetItemTime: TimeInterval) -> CMTime {
    abs(targetItemTime) <= 1.0 / 30.0
      ? CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
      : .zero
  }

  /// Point the player at whichever clip covers a sequence time, seeking to that
  /// clip's own source time.
  private func seekPlayerInternally(to sequenceSeconds: TimeInterval) {
    previewRateController?.setEnabled(false)
    player.pause()
    // A seek supersedes any pending clip handoff, even when it lands inside that
    // handoff's destination clip. Invalidate both the completion and its observer
    // gate before issuing the new seek so stale completion results cannot pause or
    // restart playback at the old clip boundary.
    handoffSeekToken = nil
    handoffSeekInFlight = false
    if speedPreviewIsPreparing {
      internalSeekToken = nil
      return
    }
    let token = UUID()
    internalSeekToken = token
    let targetItemTime: TimeInterval
    if speedPreviewItem === player.currentItem {
      guard let outputTime = previewOutputTime(atTimeline: sequenceSeconds) else {
        internalSeekToken = nil
        return
      }
      targetItemTime = outputTime
    } else if let context = sourceContext(atSequence: sequenceSeconds) {
      activeClipId = context.clip.id
      activateItemIfNeeded(for: context.clip)
      targetItemTime = context.sourceTime
    } else {
      internalSeekToken = nil
      setupTimeObserver()
      refreshPreviewRateSchedule()
      return
    }
    let rateGeneration = refreshPreviewRateSchedule()
    let rateController = previewRateController
    if let rateGeneration {
      rateController?.awaitSeekLanding(at: targetItemTime, ifGeneration: rateGeneration)
    }
    player.seek(
      to: CMTime(seconds: targetItemTime, preferredTimescale: 600),
      toleranceBefore: Self.seekToleranceBefore(for: targetItemTime),
      toleranceAfter: .zero
    ) { [weak self, weak rateController] finished in
      if finished, let rateGeneration {
        rateController?.resumeAfterSeek(ifGeneration: rateGeneration)
      }
      Task { @MainActor [weak self] in
        guard let self, internalSeekToken == token else { return }
        internalSeekToken = nil
        setupTimeObserver()
        refreshPreviewRateSchedule()
        guard finished else {
          pause()
          return
        }
        if isPlaying, player.rate == 0 {
          applyPreviewRate(speedPreviewItem == nil ? currentPreviewRate(at: currentTime) : 1,
                           startPlayback: true)
        }
      }
    }
  }

  /// Swap the player item when the sequence crosses into a different source asset.
  ///
  /// Keyed on `source`, not clip id: consecutive clips cut from the same asset share
  /// one item, so an ordinary split costs a seek rather than a reload.
  private func activateItemIfNeeded(for clip: TimelineClip) {
    guard activeItemSource != clip.source else { return }

    let item = clip.isPrimary ? primaryPlayerItem : AVPlayerItem(asset: clipAsset(for: clip))
    if player.currentItem !== item {
      player.replaceCurrentItem(with: item)
    }
    activeItemSource = clip.source
    player.currentItem?.audioTimePitchAlgorithm = .spectral
  }

  /// Clamp to the sequence axis.
  private func clampTimelineTime(_ time: CMTime) -> CMTime {
    CMTimeClampToRange(time, range: CMTimeRange(start: .zero, end: timelineDuration))
  }

  /// Quantize a timeline time for the player. Over a piece the time stays on its
  /// material; over a space it stays where it is (the space plays as black). Only
  /// the exact end of the timeline snaps back onto the last frame.
  private func normalizedTimelineTime(_ time: CMTime) -> CMTime {
    let clamped = CMTimeGetSeconds(clampTimelineTime(time))
    guard sourceContext(atSequence: clamped) == nil else {
      return activeTimelineTime(clamped)
    }
    if gap(atTimeline: clamped) != nil {
      return CMTime(seconds: clamped, preferredTimescale: 600)
    }

    var before: TimeInterval?
    var after: TimeInterval?
    for placement in placements where placement.end > placement.start {
      if placement.end <= clamped {
        before = max(before ?? 0, placement.end - 0.0001)
      } else if placement.start >= clamped {
        after = min(after ?? TimeInterval.greatestFiniteMagnitude, placement.start)
      }
    }

    let resolved: TimeInterval = switch (before, after) {
    case let (before?, after?):
      clamped - before <= after - clamped ? before : after
    case let (before?, nil):
      before
    case let (nil, after?):
      after
    case (nil, nil):
      clamped
    }
    return activeTimelineTime(resolved)
  }

  /// Quantize a timeline time over a piece to the 600 timescale without leaving its
  /// material. Trim points are arbitrary doubles: rounding an off-grid in-point to
  /// the nearest tick can land just before it, where the time reads as space (or
  /// another piece) and `seekPlayerInternally` has no clip to seek — the transport
  /// stays parked at the item end while the playhead claims the trimmed start.
  private func activeTimelineTime(_ seconds: TimeInterval) -> CMTime {
    let ticks = seconds * 600
    for candidate in [ticks.rounded(), ticks.rounded(.up), ticks.rounded(.down)] {
      let time = CMTime(value: CMTimeValue(candidate), timescale: 600)
      if sourceContext(atSequence: CMTimeGetSeconds(time)) != nil {
        return time
      }
    }
    return CMTime(seconds: seconds, preferredTimescale: 600)
  }

  // MARK: - Trim Control

  /// Move the in-point of the clip under a timeline time to that time (the piece
  /// keeps its right edge; space opens before it). GIF keeps its own stored window.
  ///
  /// The time is a timeline position, not a source position: after a cut the two
  /// differ, so it is mapped through the clip that holds it.
  func setTrimStart(_ time: CMTime, recordUndo: Bool = true) {
    guard isGIF else {
      let t = CMTimeGetSeconds(time)
      guard let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return }
      updateClip(id: placement.clip.id, sourceStart: placement.sourceTime(at: t))
      return
    }

    let oldValue = gifTrimStart
    let minDuration = CMTime(seconds: 1.0, preferredTimescale: 600)
    let maxStart = CMTimeSubtract(gifTrimEnd, minDuration)
    let clampedStart = CMTimeClampToRange(time, range: CMTimeRange(start: .zero, end: maxStart))
    gifTrimStart = clampedStart
    if CMTimeCompare(currentTime, clampedStart) < 0 {
      seek(to: clampedStart)
    }
    if recordUndo, CMTimeCompare(oldValue, clampedStart) != 0 {
      recordAction(.trimStart(old: oldValue, new: clampedStart))
    }
  }

  /// Move the out-point of the clip under a timeline time to that time (space opens
  /// after it). GIF keeps its own stored window.
  func setTrimEnd(_ time: CMTime, recordUndo: Bool = true) {
    guard isGIF else {
      let t = CMTimeGetSeconds(time)
      guard let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return }
      updateClip(id: placement.clip.id, sourceEnd: placement.sourceTime(at: t))
      return
    }

    let oldValue = gifTrimEnd
    let minDuration = CMTime(seconds: 1.0, preferredTimescale: 600)
    let minEnd = CMTimeAdd(gifTrimStart, minDuration)
    let clampedEnd = CMTimeClampToRange(time, range: CMTimeRange(start: minEnd, end: duration))
    gifTrimEnd = clampedEnd
    if CMTimeCompare(currentTime, clampedEnd) > 0 {
      seek(to: clampedEnd)
    }
    if recordUndo, CMTimeCompare(oldValue, clampedEnd) != 0 {
      recordAction(.trimEnd(old: oldValue, new: clampedEnd))
    }
  }

  /// Collapse the sequence back to one full-length primary clip.
  func resetTrim() {
    guard !isGIF else {
      gifTrimStart = .zero
      gifTrimEnd = duration
      return
    }
    clips = [TimelineClip(source: .primary, sourceDuration: CMTimeGetSeconds(duration), timelineStart: 0)]
    selectedClipId = clips.first?.id
    selectedGapStart = nil
  }

  // MARK: - Frame Extraction

  func extractFrames() async {
    // GIF files don't use AVAsset — skip frame extraction
    guard !isGIF else { return }
    guard CMTimeGetSeconds(duration) > 0 else { return }

    isExtractingFrames = true
    defer { isExtractingFrames = false }

    let startedAt = Date()
    let profile = await determineFrameExtractionProfile()
    let totalSeconds = CMTimeGetSeconds(duration)
    let cgImages = await generateFrameThumbnails(
      frameCount: profile.frameCount,
      totalSeconds: totalSeconds,
      tolerance: profile.tolerance
    )

    frameThumbnails = cgImages.map { image in
      NSImage(cgImage: image, size: NSSize(width: 120, height: 68))
    }

    DiagnosticLogger.shared.log(.info, .editor, "Frame strip extracted", context: [
      "strategy": profile.strategyLabel,
      "requestedFrames": "\(profile.frameCount)",
      "generatedFrames": "\(frameThumbnails.count)",
      "elapsedMs": "\(Int(Date().timeIntervalSince(startedAt) * 1000))",
    ])
  }

  private func determineFrameExtractionProfile() async -> FrameExtractionProfile {
    guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
      return FrameExtractionProfile(frameCount: 25, tolerance: .zero, strategyLabel: "default-no-track")
    }

    let estimatedDataRate = await (try? track.load(.estimatedDataRate)) ?? 0
    let pixelCount = naturalSize.width * naturalSize.height

    // Guardrail: heavier files (high resolution / high bitrate) get lighter extraction to keep UI responsive.
    if pixelCount >= 7_000_000 || estimatedDataRate >= 80_000_000 {
      return FrameExtractionProfile(
        frameCount: 12,
        tolerance: CMTime(value: 1, timescale: 20),
        strategyLabel: "very-heavy"
      )
    }

    if pixelCount >= 3_700_000 || estimatedDataRate >= 45_000_000 {
      return FrameExtractionProfile(
        frameCount: 16,
        tolerance: CMTime(value: 1, timescale: 30),
        strategyLabel: "heavy"
      )
    }

    return FrameExtractionProfile(frameCount: 25, tolerance: .zero, strategyLabel: "default")
  }

  private func generateFrameThumbnails(
    frameCount: Int,
    totalSeconds: Double,
    tolerance: CMTime
  ) async -> [CGImage] {
    let safeCount = max(frameCount, 1)
    let targetSize = CGSize(width: 120, height: 68)
    let inputURL = editingSourceURL

    return await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        autoreleasepool {
          let generator = AVAssetImageGenerator(asset: AVAsset(url: inputURL))
          generator.appliesPreferredTrackTransform = true
          generator.maximumSize = targetSize
          generator.requestedTimeToleranceBefore = tolerance
          generator.requestedTimeToleranceAfter = tolerance

          // Sample each cell's center so thumbnail i represents the time window
          // [i/count, (i+1)/count) of the duration — the same window the strip
          // lays out (VideoTimelineFrameStrip tiles cells of width
          // contentWidth/count). Endpoint sampling (i/(count-1)) instead drew
          // each frame off-center by up to half a cell, a drift that grows
          // with the zoom level.
          var slots: [CGImage?] = Array(repeating: nil, count: safeCount)
          for i in 0 ..< safeCount {
            let progress = (Double(i) + 0.5) / Double(safeCount)
            let time = CMTime(seconds: totalSeconds * progress, preferredTimescale: 600)
            if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
              slots[i] = cgImage
            }
          }

          // Fill decode holes from the neighboring slot so the slot count — and
          // therefore the time mapping — stays exact even when a frame fails.
          // Forward pass covers interior/trailing holes; the backward pass
          // covers any leading holes with the first decodable frame.
          var lastGood: CGImage?
          for i in 0 ..< safeCount {
            if let image = slots[i] {
              lastGood = image
            } else {
              slots[i] = lastGood
            }
          }
          var nextGood: CGImage?
          for i in stride(from: safeCount - 1, through: 0, by: -1) {
            if let image = slots[i] {
              nextGood = image
            } else {
              slots[i] = nextGood
            }
          }

          continuation.resume(returning: slots.compactMap { $0 })
        }
      }
    }
  }

  // MARK: - Save State

  func markAsSaved() {
    hasUnsavedChanges = false
    initialIsMuted = isMuted
    initialZoomSegments = zoomSegments
    initialSpeedSegments = speedSegments
    initialClips = clips
    initialBackgroundStyle = backgroundStyle
    initialBackgroundPadding = backgroundPadding
    initialBackgroundShadowIntensity = backgroundShadowIntensity
    initialBackgroundCornerRadius = backgroundCornerRadius
    initialExportSettings = exportSettings
    initialSoundClips = soundClips
    initialLaneMix = laneMix
    clearUndoHistory()
  }

  // MARK: - Undo/Redo Actions

  /// Record an action for undo support
  private func recordAction(_ action: EditorAction) {
    guard !isUndoingOrRedoing else { return }
    undoStack.append(action)
    if undoStack.count > maxUndoStackSize {
      undoStack.removeFirst()
    }
    redoStack.removeAll()
    updateUndoRedoState()
  }

  private func finishSegmentEdits() {
    let zoomIDs = Array(zoomEditOriginals.keys)
    let speedIDs = Array(speedEditOriginals.keys)
    for id in zoomIDs { endZoomEdit(id: id) }
    for id in speedIDs { endSpeedEdit(id: id) }
    interruptedZoomEdits.formUnion(zoomIDs)
    interruptedSpeedEdits.formUnion(speedIDs)
  }

  /// Undo the last action
  func undo() {
    finishSegmentEdits()
    guard let action = undoStack.popLast() else { return }
    DiagnosticLogger.shared.log(.debug, .editor, "Undo", context: ["stackDepth": "\(undoStack.count)"])
    isUndoingOrRedoing = true
    defer {
      isUndoingOrRedoing = false
      updateUndoRedoState()
    }

    switch action {
    case .trimStart(let old, let new):
      trimStart = old
      redoStack.append(.trimStart(old: new, new: old))

    case .trimEnd(let old, let new):
      trimEnd = old
      redoStack.append(.trimEnd(old: new, new: old))

    case .addZoom(let segment):
      zoomSegments.removeAll { $0.id == segment.id }
      if selectedZoomId == segment.id { selectedZoomId = nil }
      redoStack.append(.removeZoom(segment: segment))

    case .removeZoom(let segment):
      zoomSegments.append(segment)
      redoStack.append(.addZoom(segment: segment))

    case .updateZoom(let old, let new):
      if let index = zoomSegments.firstIndex(where: { $0.id == new.id }) {
        zoomSegments[index] = old
      }
      redoStack.append(.updateZoom(old: new, new: old))

    case .addSpeed(let segment):
      speedSegments.removeAll { $0.id == segment.id }
      if selectedSpeedId == segment.id { selectedSpeedId = nil }
      redoStack.append(.removeSpeed(segment: segment))

    case .removeSpeed(let segment):
      speedSegments.append(segment)
      redoStack.append(.addSpeed(segment: segment))

    case .updateSpeed(let old, let new):
      if let index = speedSegments.firstIndex(where: { $0.id == new.id }) {
        speedSegments[index] = old
      }
      redoStack.append(.updateSpeed(old: new, new: old))

    case .toggleMute(let old, _):
      isMuted = old
      redoStack.append(.toggleMute(old: !old, new: old))

    case .updateBackground(
      let oldStyle,
      let newStyle,
      let oldPadding,
      let newPadding,
      let oldShadow,
      let newShadow,
      let oldCorner,
      let newCorner
    ):
      backgroundStyle = oldStyle
      backgroundPadding = oldPadding
      backgroundShadowIntensity = oldShadow
      backgroundCornerRadius = oldCorner
      redoStack.append(.updateBackground(
        oldStyle: newStyle,
        newStyle: oldStyle,
        oldPadding: newPadding,
        newPadding: oldPadding,
        oldShadow: newShadow,
        newShadow: oldShadow,
        oldCorner: newCorner,
        newCorner: oldCorner
      ))

    case .updateClip(let old, let new):
      replaceClipSilently(id: new.id, with: old)
      redoStack.append(.updateClip(old: new, new: old))

    case .moveClip(let id, let fromIndex, let toIndex):
      moveClipSilently(id: id, to: fromIndex)
      redoStack.append(.moveClip(id: id, fromIndex: toIndex, toIndex: fromIndex))

    case .splitClip(let original, let index, let first, let second):
      // Rejoin: drop both halves and restore the clip they came from.
      removeClipSilently(id: first.id)
      removeClipSilently(id: second.id)
      insertClipSilently(original, at: index)
      redoStack.append(.splitClip(original: original, index: index, first: first, second: second))

    case .replaceClips(let old, let new):
      replaceClipsSilently(with: old)
      redoStack.append(.replaceClips(old: new, new: old))

    case .replaceSoundClips(let old, let new):
      soundClips = old
      lastSoundEdit = nil
      redoStack.append(.replaceSoundClips(old: new, new: old))

    case .laneMix(let old, let new):
      laneMix = old
      lastSoundEdit = nil
      redoStack.append(.laneMix(old: new, new: old))
    }
  }

  /// Redo the last undone action
  func redo() {
    finishSegmentEdits()
    guard let action = redoStack.popLast() else { return }
    DiagnosticLogger.shared.log(.debug, .editor, "Redo", context: ["stackDepth": "\(redoStack.count)"])
    isUndoingOrRedoing = true
    defer {
      isUndoingOrRedoing = false
      updateUndoRedoState()
    }

    switch action {
    case .trimStart(let old, let new):
      trimStart = old
      undoStack.append(.trimStart(old: new, new: old))

    case .trimEnd(let old, let new):
      trimEnd = old
      undoStack.append(.trimEnd(old: new, new: old))

    case .addZoom(let segment):
      zoomSegments.removeAll { $0.id == segment.id }
      if selectedZoomId == segment.id { selectedZoomId = nil }
      undoStack.append(.removeZoom(segment: segment))

    case .removeZoom(let segment):
      zoomSegments.append(segment)
      undoStack.append(.addZoom(segment: segment))

    case .updateZoom(let old, let new):
      if let index = zoomSegments.firstIndex(where: { $0.id == new.id }) {
        zoomSegments[index] = old
      }
      undoStack.append(.updateZoom(old: new, new: old))

    case .addSpeed(let segment):
      speedSegments.removeAll { $0.id == segment.id }
      if selectedSpeedId == segment.id { selectedSpeedId = nil }
      undoStack.append(.removeSpeed(segment: segment))

    case .removeSpeed(let segment):
      speedSegments.append(segment)
      undoStack.append(.addSpeed(segment: segment))

    case .updateSpeed(let old, let new):
      if let index = speedSegments.firstIndex(where: { $0.id == new.id }) {
        speedSegments[index] = old
      }
      undoStack.append(.updateSpeed(old: new, new: old))

    case .toggleMute(let old, _):
      isMuted = old
      undoStack.append(.toggleMute(old: !old, new: old))

    case .updateBackground(
      let oldStyle,
      let newStyle,
      let oldPadding,
      let newPadding,
      let oldShadow,
      let newShadow,
      let oldCorner,
      let newCorner
    ):
      backgroundStyle = oldStyle
      backgroundPadding = oldPadding
      backgroundShadowIntensity = oldShadow
      backgroundCornerRadius = oldCorner
      undoStack.append(.updateBackground(
        oldStyle: newStyle,
        newStyle: oldStyle,
        oldPadding: newPadding,
        newPadding: oldPadding,
        oldShadow: newShadow,
        newShadow: oldShadow,
        oldCorner: newCorner,
        newCorner: oldCorner
      ))

    case .updateClip(let old, let new):
      replaceClipSilently(id: new.id, with: old)
      undoStack.append(.updateClip(old: new, new: old))

    case .moveClip(let id, let fromIndex, let toIndex):
      moveClipSilently(id: id, to: fromIndex)
      undoStack.append(.moveClip(id: id, fromIndex: toIndex, toIndex: fromIndex))

    case .splitClip(let original, let index, let first, let second):
      // Re-split: the undo handler rejoined the halves, so redo has to divide again.
      removeClipSilently(id: original.id)
      insertClipSilently(first, at: index)
      insertClipSilently(second, at: index + 1)
      undoStack.append(.splitClip(original: original, index: index, first: first, second: second))

    case .replaceClips(let old, let new):
      replaceClipsSilently(with: old)
      undoStack.append(.replaceClips(old: new, new: old))

    case .replaceSoundClips(let old, let new):
      soundClips = old
      lastSoundEdit = nil
      undoStack.append(.replaceSoundClips(old: new, new: old))

    case .laneMix(let old, let new):
      laneMix = old
      lastSoundEdit = nil
      undoStack.append(.laneMix(old: new, new: old))
    }
  }

  private func updateUndoRedoState() {
    let undoAvailable = !undoStack.isEmpty
    let redoAvailable = !redoStack.isEmpty
    if canUndo != undoAvailable { canUndo = undoAvailable }
    if canRedo != redoAvailable { canRedo = redoAvailable }
  }

  private func clearUndoHistory() {
    undoStack.removeAll()
    redoStack.removeAll()
    lastSoundEdit = nil
    updateUndoRedoState()
  }

  /// Change a lane header's level or mute; a drag (same key) is one undo step.
  func setLaneMix(coalescingKey: String? = nil, _ change: (inout VideoEditorLaneMix) -> Void) {
    var new = laneMix
    change(&new)
    new.soundsLevel = min(1, max(0, new.soundsLevel))
    new.musicLevel = min(1, max(0, new.musicLevel))
    let old = laneMix
    guard new != old else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let coalescingKey, let last = lastSoundEdit, last.key == coalescingKey, now - last.at < 1.0,
       case .laneMix(let original, _)? = undoStack.last {
      undoStack[undoStack.count - 1] = .laneMix(old: original, new: new)
      redoStack.removeAll()
    } else {
      recordAction(.laneMix(old: old, new: new))
    }
    laneMix = new
    lastSoundEdit = coalescingKey.map { ($0, now) }
    updateUndoRedoState()
  }

  /// The sound effects' lane level, 0…1 (one undo step per drag).
  func setSoundsLevel(_ level: Double) {
    setLaneMix(coalescingKey: "sounds-level") { $0.soundsLevel = level }
  }

  /// The player item the preview plays for the current recipe — the same
  /// composition and audio mix — so a measurement can render exactly what the
  /// preview plays (`VideoEditorPreviewSyncProbe`).
  func makePreviewItemForMeasurement() async throws -> AVPlayerItem {
    let (item, layout) = try await makeSpeedPreviewItem(
      clips: clips,
      map: sequenceMap,
      sounds: soundPlacements()
    )
    item.audioMix = VideoEditorSoundComposer.audioMix(base: nil, layout: layout, gains: soundGains)
    return item
  }

  /// A sound finished rendering: lay the new file into the preview.
  func rebuildPreviewForSounds() {
    scheduleSpeedPreviewRebuild()
  }

  /// Replace the Sounds lane and record one undo step. Edits sharing a
  /// `coalescingKey` within a second (a slider drag) merge into the first one.
  func commitSoundClips(_ newClips: [VideoEditorSoundClip], coalescingKey: String? = nil) {
    let old = soundClips
    guard newClips != old else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let coalescingKey,
       let last = lastSoundEdit,
       last.key == coalescingKey,
       now - last.at < 1.0,
       case .replaceSoundClips(let original, _)? = undoStack.last {
      undoStack[undoStack.count - 1] = .replaceSoundClips(old: original, new: newClips)
      redoStack.removeAll()
      soundClips = newClips
      lastSoundEdit = (coalescingKey, now)
      updateUndoRedoState()
      return
    }
    soundClips = newClips
    recordAction(.replaceSoundClips(old: old, new: newClips))
    lastSoundEdit = coalescingKey.map { ($0, now) }
  }

  // MARK: - File Operations

  /// Open the source file location in Finder
  func openInFinder() {
    let sourceAccess = SandboxFileAccessManager.shared.beginAccessingURL(sourceURL)
    defer { sourceAccess.stop() }
    NSWorkspace.shared.activateFileViewerSelecting([sourceURL])
  }

  /// Rename the source file
  func renameFile(to newName: String) throws {
    DiagnosticLogger.shared.log(
      .info,
      .editor,
      "Renaming file",
      context: ["from": sourceURL.lastPathComponent, "to": newName]
    )
    let oldSourceURL = sourceURL
    let directory = sourceURL.deletingLastPathComponent()
    let sourceAccess = SandboxFileAccessManager.shared.beginAccessingURL(oldSourceURL)
    let directoryAccess = SandboxFileAccessManager.shared.beginAccessingURL(directory)
    defer {
      sourceAccess.stop()
      directoryAccess.stop()
    }

    let ext = sourceURL.pathExtension
    let sanitizedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !sanitizedName.isEmpty else {
      throw NSError(domain: "VideoEditor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Filename cannot be empty"])
    }

    let newURL = directoryAccess.url.appendingPathComponent(sanitizedName).appendingPathExtension(ext)

    guard newURL != sourceURL else { return }

    guard !FileManager.default.fileExists(atPath: newURL.path) else {
      throw NSError(
        domain: "VideoEditor",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "A file with this name already exists"]
      )
    }

    try FileManager.default.moveItem(at: sourceAccess.url, to: newURL)

    do {
      try RecordingMetadataStore.moveAssociation(from: oldSourceURL, to: newURL)
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Metadata association move failed during rename")
      print("[RecordingMetadata] Failed to move metadata association during rename: \(error.localizedDescription)")
    }

    sourceURL = newURL
    if originalURL == oldSourceURL {
      originalURL = newURL
    }
  }

  /// Replace wrote the capture under a new container extension (e.g. MOV → MP4) and
  /// removed the old file. Point the editor at the file that now exists, so the recipe
  /// is persisted against it rather than against a path that is gone.
  func adoptReplacedOriginal(at url: URL) {
    guard url != originalURL else { return }
    if sourceURL == originalURL {
      sourceURL = url
    }
    originalURL = url
  }

  // MARK: - Automatic camera

  /// A project opened for the first time, with a pointer track: zooms that
  /// follow the pointer wherever something happens (clicks, typing, drags),
  /// and the whole picture in the pauses between. They are ordinary zoom
  /// blocks: move, change or delete them like any other.
  private func seedAutomaticCamera(duration: TimeInterval) {
    guard let project, hasMouseTrackingData, zoomSegments.isEmpty, duration > 0 else { return }
    let actions: Set<String> = ["click", "key", "space", "enter", "grab", "release"]
    let times = project.record.importedSounds
      .filter { actions.contains($0.kind) }
      .map(\.start)
      .sorted()
    let segments = Self.automaticCameraSegments(actionTimes: times, duration: duration)
    guard !segments.isEmpty else { return }
    zoomSegments = segments
    initialZoomSegments = segments
  }

  /// Zoom blocks around bursts of activity: actions less than `pause` apart
  /// share a block, which opens a little before the first and holds a little
  /// after the last. Blocks never overlap and never pass a block's longest length.
  nonisolated static func automaticCameraSegments(
    actionTimes: [TimeInterval],
    duration: TimeInterval,
    zoomLevel: CGFloat = 1.6,
    pause: TimeInterval = 2.2,
    lead: TimeInterval = 0.5,
    hold: TimeInterval = 1.0
  ) -> [ZoomSegment] {
    var spans: [(start: TimeInterval, end: TimeInterval)] = []
    for time in actionTimes where time >= 0 && time <= duration {
      let start = max(0, time - lead), end = min(duration, time + hold)
      if let last = spans.last, start - last.end < pause - lead - hold {
        spans[spans.count - 1].end = max(last.end, end)
      } else {
        spans.append((start, end))
      }
    }
    var segments: [ZoomSegment] = []
    for span in spans {
      var start = span.start
      // Longer than one block may be: several, end to end.
      while span.end - start > ZoomSegment.minDuration {
        let length = min(ZoomSegment.maxDuration, span.end - start)
        segments.append(ZoomSegment(startTime: start, duration: length, zoomLevel: zoomLevel, zoomType: .auto))
        start += length
      }
    }
    return segments
  }

  // MARK: - Zoom Management

  /// Add a new zoom segment at the specified structural timeline time.
  @discardableResult
  func addZoom(at time: TimeInterval) -> UUID {
    let canUseAutoFocus = sourceContext(atSequence: time)?.clip.isPrimary == true
    DiagnosticLogger.shared.log(
      .debug,
      .editor,
      "Adding zoom segment",
      context: [
        "time": String(format: "%.2f", time),
        "type": hasMouseTrackingData && canUseAutoFocus ? "auto" : "manual",
      ]
    )
    let videoDuration = CMTimeGetSeconds(timelineDuration)
    guard videoDuration > 0 else { return UUID() }
    let defaultZoomType: ZoomType = hasMouseTrackingData && canUseAutoFocus ? .auto : .manual
    let segment = ZoomSegment(
      startTime: max(0, time - ZoomSegment.defaultDuration / 2),
      duration: ZoomSegment.defaultDuration,
      zoomLevel: ZoomSegment.defaultZoomLevel,
      zoomCenter: CGPoint(x: 0.5, y: 0.5),
      zoomType: defaultZoomType
    ).clamped(to: videoDuration)

    zoomSegments.append(segment)
    selectedZoomId = segment.id
    recordAction(.addZoom(segment: segment))
    return segment.id
  }

  /// Remove a zoom segment by ID
  func removeZoom(id: UUID) {
    DiagnosticLogger.shared.log(.debug, .editor, "Removing zoom segment", context: ["id": id.uuidString])
    guard let segment = zoomSegments.first(where: { $0.id == id }) else { return }
    zoomSegments.removeAll { $0.id == id }
    if selectedZoomId == id {
      selectedZoomId = nil
    }
    recordAction(.removeZoom(segment: segment))
  }

  /// Update zoom segment properties
  func beginZoomEdit(id: UUID) {
    guard !isPerformanceWorkClosed else { return }
    interruptedZoomEdits.remove(id)
    guard zoomEditOriginals[id] == nil,
          let segment = zoomSegments.first(where: { $0.id == id }) else { return }
    zoomEditOriginals[id] = segment
  }

  func endZoomEdit(id: UUID) {
    if interruptedZoomEdits.remove(id) != nil { return }
    guard !isPerformanceWorkClosed else {
      zoomEditOriginals.removeValue(forKey: id)
      return
    }
    guard let old = zoomEditOriginals.removeValue(forKey: id),
          let new = zoomSegments.first(where: { $0.id == id }), old != new else { return }
    recordAction(.updateZoom(old: old, new: new))
  }

  func beginSpeedEdit(id: UUID) {
    guard !isPerformanceWorkClosed else { return }
    interruptedSpeedEdits.remove(id)
    guard speedEditOriginals[id] == nil,
          let segment = speedSegments.first(where: { $0.id == id }) else { return }
    speedEditOriginals[id] = segment
    beginSpeedTrackDrag()
  }

  func endSpeedEdit(id: UUID) {
    if interruptedSpeedEdits.remove(id) != nil { return }
    guard !isPerformanceWorkClosed else {
      speedEditOriginals.removeValue(forKey: id)
      return
    }
    if let old = speedEditOriginals.removeValue(forKey: id),
       let new = speedSegments.first(where: { $0.id == id }), old != new {
      recordAction(.updateSpeed(old: old, new: new))
    }
    endSpeedTrackDrag()
    recalculateEstimatedFileSize(immediate: true)
  }

  func resolvedZoomSegment(id: UUID, startTime: TimeInterval, duration: TimeInterval) -> ZoomSegment? {
    guard var segment = zoomSegments.first(where: { $0.id == id }) else { return nil }
    let upper = CMTimeGetSeconds(timelineDuration)
    segment.startTime = max(0, min(startTime, upper - ZoomSegment.minDuration))
    segment.duration = max(ZoomSegment.minDuration, min(duration, upper - segment.startTime))
    return segment
  }

  func resolvedSpeedSegment(id: UUID, startTime: TimeInterval, duration: TimeInterval) -> SpeedSegment? {
    guard var segment = speedSegments.first(where: { $0.id == id }),
          let range = clampedSpeedRange(startTime ... (startTime + max(0, duration)), excluding: id) else { return nil }
    segment.startTime = range.start
    segment.duration = range.duration
    return segment
  }

  func updateZoom(
    id: UUID,
    startTime: TimeInterval? = nil,
    duration: TimeInterval? = nil,
    zoomLevel: CGFloat? = nil,
    zoomCenter: CGPoint? = nil,
    zoomType: ZoomType? = nil,
    followSpeed: Double? = nil,
    focusMargin: CGFloat? = nil,
    isEnabled: Bool? = nil
  ) {
    guard !interruptedZoomEdits.contains(id) else { return }
    let interval = PerfSignpost.VideoEditor.beginInterval("ZoomMutation")
    defer { PerfSignpost.VideoEditor.endInterval(interval) }
    guard let index = zoomSegments.firstIndex(where: { $0.id == id }) else { return }

    var segment = zoomSegments[index]
    if startTime != nil || duration != nil,
       let resolved = resolvedZoomSegment(
        id: id, startTime: startTime ?? segment.startTime,
        duration: duration ?? segment.duration
       ) {
      segment.startTime = resolved.startTime
      if duration != nil { segment.duration = resolved.duration }
    }
    if let zoomLevel {
      segment.zoomLevel = max(ZoomSegment.minZoomLevel, min(zoomLevel, ZoomSegment.maxZoomLevel))
    }
    if let zoomCenter {
      segment.zoomCenter = CGPoint(
        x: max(0, min(zoomCenter.x, 1)),
        y: max(0, min(zoomCenter.y, 1))
      )
    }
    if let zoomType {
      segment.zoomType = zoomType
    }
    if let followSpeed {
      segment.followSpeed = AutoFocusSettings.clampFollowSpeed(followSpeed)
    }
    if let focusMargin {
      segment.focusMargin = AutoFocusSettings.clampFocusMargin(focusMargin)
    }
    if let isEnabled {
      segment.isEnabled = isEnabled
    }

    let old = zoomSegments[index]
    guard segment != old else { return }
    zoomSegments[index] = segment
    if zoomEditOriginals[id] == nil { recordAction(.updateZoom(old: old, new: segment)) }
  }

  func setZoomMode(id: UUID, zoomType: ZoomType) {
    guard zoomType != .auto || hasMouseTrackingData else { return }
    updateZoom(id: id, zoomType: zoomType)
  }

  func cameraState(
    at time: TimeInterval,
    transitionDuration: TimeInterval? = nil
  ) -> VideoEditorCameraState {
    let effectiveDuration = ZoomCalculator.clampTransitionDuration(
      transitionDuration ?? zoomTransitionDuration
    )
    // Zoom segments are authored directly on the structural timeline. Auto-focus
    // samples are the one source-bound input; map them to the current clip sequence.
    // The mapper holds the last center across inserted clips instead of interpolating
    // through missing source data.
    return VideoEditorAutoFocusEngine.resolvedCameraState(
      at: time,
      segments: zoomSegments,
      autoFocusPaths: mappedAutoFocusPaths,
      transitionDuration: effectiveDuration
    )
  }

  func autoFocusPath(for segment: ZoomSegment) -> [AutoFocusCameraSample] {
    autoFocusPaths[segment.id] ?? []
  }

  /// Select a zoom segment
  func selectZoom(id: UUID?) {
    selectedZoomId = id
    if id != nil { clearSoundSelection() }
  }

  /// Select a zoom segment and open its configuration in the left sidebar rail.
  func openZoomConfiguration(id: UUID) {
    guard zoomSegments.contains(where: { $0.id == id }) else { return }
    selectedZoomId = id
    leftSidebarPanel = .zoom
    isLeftSidebarVisible = true
  }

  /// Toggle zoom enabled state
  func toggleZoomEnabled(id: UUID) {
    guard let index = zoomSegments.firstIndex(where: { $0.id == id }) else { return }
    zoomSegments[index].isEnabled.toggle()
  }

  // MARK: - Speed Segment Mutators (Timelapse)

  /// Clamp a desired absolute range to the structural timeline and to gaps between
  /// other enabled speed segments (no overlap). Returns nil when the remaining room
  /// is smaller than the minimum segment duration.
  private func clampedSpeedRange(
    _ range: ClosedRange<TimeInterval>,
    excluding id: UUID?
  ) -> (start: TimeInterval, duration: TimeInterval)? {
    let lowerBound = 0.0
    let upperBound = CMTimeGetSeconds(timelineDuration)
    guard upperBound - lowerBound >= SpeedSegment.minDuration else { return nil }

    var start = max(lowerBound, range.lowerBound)
    var end = min(upperBound, range.upperBound)

    // Shrink against the nearest neighbouring segments so the result never overlaps.
    let neighbours = speedSegments.filter { $0.id != id && $0.isEnabled }
    let desiredMid = (start + end) / 2
    for other in neighbours {
      let oStart = max(lowerBound, other.startTime)
      let oEnd = min(upperBound, other.endTime)
      guard oEnd > oStart else { continue }
      // Neighbour fully precedes the desired midpoint → push our start past it.
      if oEnd <= desiredMid {
        start = max(start, oEnd)
      } else if oStart >= desiredMid {
        // Neighbour follows the midpoint → pull our end before it.
        end = min(end, oStart)
      } else {
        // Neighbour straddles the midpoint → no room.
        return nil
      }
    }

    guard end - start >= SpeedSegment.minDuration else { return nil }
    return (start, end - start)
  }

  /// Add a speed segment centered at a structural timeline time, using the default
  /// duration and rate.
  @discardableResult
  func addSpeed(at time: TimeInterval) -> UUID? {
    guard !isGIF else { return nil }
    let half = SpeedSegment.defaultDuration / 2
    return addSpeed(range: (time - half) ... (time + half), rate: SpeedSegment.defaultRate)
  }

  /// Add a speed segment for an explicit structural timeline range + rate. Clamps to
  /// the timeline and neighbouring speed segments.
  @discardableResult
  func addSpeed(range: ClosedRange<TimeInterval>, rate: Double) -> UUID? {
    guard let (start, duration) = clampedSpeedRange(range, excluding: nil) else {
      DiagnosticLogger.shared.log(.debug, .editor, "Speed segment add rejected (no room)")
      return nil
    }
    let segment = SpeedSegment(startTime: start, duration: duration, rate: SpeedSegment.clampRate(rate))
    DiagnosticLogger.shared.log(
      .debug,
      .editor,
      "Adding speed segment",
      context: ["start": String(format: "%.2f", start), "rate": String(format: "%.2f", segment.rate)]
    )
    speedSegments.append(segment)
    selectedSpeedId = segment.id
    recordAction(.addSpeed(segment: segment))
    return segment.id
  }

  /// Remove a speed segment by ID.
  func removeSpeed(id: UUID) {
    endSpeedEdit(id: id)
    guard let segment = speedSegments.first(where: { $0.id == id }) else { return }
    DiagnosticLogger.shared.log(.debug, .editor, "Removing speed segment", context: ["id": id.uuidString])
    speedSegments.removeAll { $0.id == id }
    if selectedSpeedId == id { selectedSpeedId = nil }
    recordAction(.removeSpeed(segment: segment))
  }

  /// Update a speed segment's rate and/or range. Range changes are clamped against the
  /// structural timeline bounds and neighbouring segments; an update that loses all room
  /// is ignored.
  func updateSpeed(
    id: UUID,
    rate: Double? = nil,
    startTime: TimeInterval? = nil,
    duration: TimeInterval? = nil
  ) {
    guard !interruptedSpeedEdits.contains(id) else { return }
    let interval = PerfSignpost.VideoEditor.beginInterval("SpeedMutation")
    defer { PerfSignpost.VideoEditor.endInterval(interval) }
    guard let index = speedSegments.firstIndex(where: { $0.id == id }) else { return }
    let old = speedSegments[index]
    var new = old

    if let rate { new.rate = SpeedSegment.clampRate(rate) }

    if startTime != nil || duration != nil {
      guard let resolved = resolvedSpeedSegment(
        id: id, startTime: startTime ?? old.startTime, duration: duration ?? old.duration
      ) else { return }
      new.startTime = resolved.startTime
      new.duration = resolved.duration
    }

    guard new != old else { return }
    speedSegments[index] = new
    if speedEditOriginals[id] == nil { recordAction(.updateSpeed(old: old, new: new)) }
  }

  /// Select a speed segment (nil clears selection).
  func selectSpeed(id: UUID?) {
    selectedSpeedId = id
    if id != nil { clearSoundSelection() }
  }

  /// Toggle a speed segment's enabled state (undoable — affects output duration).
  func toggleSpeedEnabled(id: UUID) {
    guard let index = speedSegments.firstIndex(where: { $0.id == id }) else { return }
    let old = speedSegments[index]
    var new = old
    new.isEnabled.toggle()
    speedSegments[index] = new
    recordAction(.updateSpeed(old: old, new: new))
  }

  /// Remove every speed segment (undoable — records one removal per segment).
  func removeAllSpeeds() {
    let ids = speedSegments.map(\.id)
    for id in ids {
      removeSpeed(id: id)
    }
  }

  // MARK: - Clip Management (split, delete, space, move, trim, insert)

  /// Mutators that do not touch the undo stack. Undo/redo replays through these;
  /// the public operations below wrap them with `recordAction`.
  private func insertClipSilently(_ clip: TimelineClip, at index: Int) {
    clips.insert(clip, at: max(0, min(index, clips.count)))
  }

  private func removeClipSilently(id: UUID) {
    clips.removeAll { $0.id == id }
    if selectedClipId == id { selectedClipId = nil }
  }

  private func replaceClipSilently(id: UUID, with clip: TimelineClip) {
    guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
    clips[index] = clip
  }

  private func replaceClipsSilently(with newClips: [TimelineClip]) {
    clips = newClips
    if let id = selectedClipId, !clips.contains(where: { $0.id == id }) {
      selectedClipId = clips.first?.id
    }
  }

  private func moveClipSilently(id: UUID, to index: Int) {
    guard let from = clips.firstIndex(where: { $0.id == id }) else { return }
    let target = max(0, min(index, clips.count - 1))
    guard target != from else { return }
    clips = TimelineSequence.moving(from: from, to: target, in: clips)
  }

  /// Apply a whole-timeline edit as one undo step.
  private func applyClipsEdit(_ newClips: [TimelineClip]) {
    let old = clips
    guard newClips != old else { return }
    replaceClipsSilently(with: newClips)
    recordAction(.replaceClips(old: old, new: newClips))
    updateClipActionAvailability()
  }

  func selectClip(id: UUID?) {
    selectedClipId = id
    if id != nil { clearSoundSelection() }
    if id != nil { selectedGapStart = nil }
    updateClipActionAvailability()
  }

  /// Select the space starting at `start` (a space and a piece are never both selected).
  func selectGap(startingAt start: TimeInterval?) {
    selectedGapStart = start.flatMap { start in
      gaps.first { abs($0.start - start) < 0.001 }?.start
    }
    if selectedGapStart != nil { selectedClipId = nil }
    updateClipActionAvailability()
  }

  /// The clip a delete/split acts on: the explicit selection, else the one under
  /// the playhead.
  var targetClip: TimelineClip? {
    selectedClip ?? activePlacement?.clip
  }

  /// Backing asset for a clip. `.file` assets are cached per URL so duplicated
  /// clips share one decoder.
  func clipAsset(for clip: TimelineClip) -> AVAsset {
    switch clip.source {
    case .primary:
      return asset
    case .file(let url):
      if let cached = clipAssets[url] { return cached }
      let loaded = AVAsset(url: url)
      clipAssets[url] = loaded
      return loaded
    }
  }

  // MARK: Split

  /// Split the clip under the playhead into two clips at that frame.
  func splitAtPlayhead() {
    split(atTimeline: CMTimeGetSeconds(currentTime))
  }

  /// Whether a cut at this timeline time would split a clip. False over a space and
  /// within `TimelineClip.minDuration` of an edge.
  func canSplit(atTimeline t: TimeInterval) -> Bool {
    guard !isGIF, let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return false }
    let cutPoint = placement.sourceTime(at: t)
    return cutPoint - placement.clip.sourceStart >= TimelineClip.minDuration
      && placement.clip.sourceEnd - cutPoint >= TimelineClip.minDuration
  }

  /// Split the clip under a timeline time into two clips at that frame. Both halves
  /// stay exactly where they were on the timeline.
  ///
  /// Both halves must clear `TimelineClip.minDuration`, so splitting right at a clip
  /// edge is a no-op rather than creating a sliver. Returns whether a cut happened.
  @discardableResult
  func split(atTimeline t: TimeInterval) -> Bool {
    guard canSplit(atTimeline: t),
          let placement = TimelineSequence.activePlacement(at: t, in: placements)
    else { return false }

    let original = placement.clip
    let cutPoint = placement.sourceTime(at: t)

    let first = TimelineClip(
      source: original.source,
      sourceDuration: original.sourceDuration,
      sourceStart: original.sourceStart,
      sourceEnd: cutPoint,
      timelineStart: placement.start
    )
    let second = TimelineClip(
      source: original.source,
      sourceDuration: original.sourceDuration,
      sourceStart: cutPoint,
      sourceEnd: original.sourceEnd,
      timelineStart: placement.sequenceTime(atSource: cutPoint)
    )

    DiagnosticLogger.shared.log(.debug, .editor, "Split clip", context: [
      "at": String(format: "%.2f", t),
      "source": String(format: "%.2f", cutPoint),
    ])

    clips.replaceSubrange(placement.index ... placement.index, with: [first, second])
    recordAction(.splitClip(original: original, index: placement.index, first: first, second: second))
    // The new boundary belongs to the second half.
    selectedClipId = second.id
    selectedGapStart = nil
    updateClipActionAvailability()
    return true
  }

  // MARK: Delete (close up)

  /// Remove a clip; everything after it moves left by its length. A space before
  /// it stays where it was.
  func removeClip(id: UUID) {
    guard !isGIF else { return }
    guard clips.count > 1 else { return } // never leave an empty timeline
    guard let index = clips.firstIndex(where: { $0.id == id }) else { return }

    let clip = clips[index]
    let gapStart = sequenceStart(ofClip: id) ?? 0
    applyClipsEdit(TimelineSequence.removingClip(at: index, from: clips))

    DiagnosticLogger.shared.log(.debug, .editor, "Removed clip", context: [
      "index": "\(index)",
      "duration": String(format: "%.2fs", clip.duration),
    ])

    // Select the clip that slid into its place and park the playhead there.
    selectedClipId = clips.indices.contains(index) ? clips[index].id : clips.last?.id
    let structuralDuration = CMTimeGetSeconds(timelineDuration)
    seek(to: CMTime(seconds: min(gapStart, structuralDuration), preferredTimescale: 600))
    updateClipActionAvailability()
  }

  /// Delete the selected clip, falling back to the one under the playhead.
  func deleteSelectedClip() {
    guard let clip = targetClip else { return }
    removeClip(id: clip.id)
  }

  // MARK: Space

  /// Remove one space: the pieces either side of it join, everything after it moves
  /// left by its length, and the playhead keeps its place in the footage.
  func removeGap(_ gap: TimelineSequence.Gap) {
    guard !isGIF, gaps.contains(gap) else { return }
    let t = CMTimeGetSeconds(currentTime)
    applyClipsEdit(TimelineSequence.removingGap(gap, from: clips))
    selectedGapStart = nil
    DiagnosticLogger.shared.log(.debug, .editor, "Removed space", context: [
      "duration": String(format: "%.2fs", gap.duration),
    ])
    let landed = t >= gap.end ? t - gap.duration : min(t, gap.start)
    seek(to: CMTime(seconds: landed, preferredTimescale: 600))
  }

  /// Remove the selected space.
  func removeSelectedGap() {
    guard let gap = selectedGap else { return }
    removeGap(gap)
  }

  /// Remove every space: the pieces close up from the start, in order.
  func removeAllGaps() {
    guard !isGIF, hasGaps else { return }
    // Keep the playhead on the same frame: find it in its piece before packing.
    let t = CMTimeGetSeconds(currentTime)
    let context = sourceContext(atSequence: t)
    let count = gaps.count
    applyClipsEdit(TimelineSequence.removingAllGaps(from: clips))
    selectedGapStart = nil
    DiagnosticLogger.shared.log(.debug, .editor, "Removed all space", context: ["spaces": "\(count)"])
    if let context, let placement = placementForClip(context.clip.id) {
      seek(to: CMTime(seconds: placement.sequenceTime(atSource: context.sourceTime), preferredTimescale: 600))
    } else {
      seek(to: CMTime(seconds: min(t, CMTimeGetSeconds(timelineDuration)), preferredTimescale: 600))
    }
  }

  /// ⌫: remove the selected space, else delete the selected piece.
  func deleteSelection() {
    if hasSoundSelection {
      deleteSelectedSounds()
    } else if selectedGap != nil {
      removeSelectedGap()
    } else {
      deleteSelectedClip()
    }
  }

  /// Whether ⌫ / the delete button would do anything.
  var canDeleteSelection: Bool {
    hasSoundSelection || selectedGap != nil || canDeleteSelectedClip
  }

  // MARK: Keys

  /// Run one of the editor's single keys. ⌫ deletes the selected zoom or speed block
  /// first, then the selected space, then the selected piece. Returns whether the
  /// key was used (so it does not fall through to a beep).
  func perform(_ command: VideoEditorKeyCommand) -> Bool {
    guard !isGIF, !isExporting else { return false }
    switch command {
    case .selectTool:
      timelineTool = .select
    case .cutTool:
      timelineTool = .cut
    case .cutAtPlayhead:
      splitAtPlayhead()
    case .selectAll:
      // ⌘A selects every sound effect of a project (the lane is the only
      // multi-selection on the timeline).
      guard !effectSounds.isEmpty else { return false }
      selectAllSoundEffects()
    case .deselect:
      if recordingSession != nil {
        finishRecording(keep: false)
        return true
      }
      guard hasSoundSelection || inspectedSoundId != nil else { return false }
      inspectedSoundId = nil
      clearSoundSelection()
    case .deleteSelection:
      if hasSoundSelection {
        deleteSelectedSounds()
      } else if let id = selectedZoomId {
        removeZoom(id: id)
      } else if let id = selectedSpeedId {
        removeSpeed(id: id)
      } else {
        deleteSelection()
      }
    case .step(let frames):
      // With sounds selected the arrows move them a frame, else the playhead.
      if hasSoundSelection { return nudgeSelectedSounds(frames: frames) }
      stepTimeline(by: Double(frames) / max(1, frameRate))
    case .jump(let seconds):
      if hasSoundSelection { return nudgeSelectedSounds(frames: seconds < 0 ? -10 : 10) }
      stepTimeline(by: seconds)
    case .record:
      guard project != nil else { return false }
      toggleRecording()
    case .copySounds:
      return hasSoundSelection && copySelectedSounds()
    case .pasteSounds:
      return pasteSounds()
    case .duplicateSounds:
      return hasSoundSelection && duplicateSelectedSounds()
    }
    return true
  }

  // MARK: Delete before / after the playhead

  /// Whether "Delete Before Playhead" would remove anything.
  var canDeleteBeforePlayhead: Bool {
    clipsKeeping(afterTimeline: CMTimeGetSeconds(currentTime)).map { $0 != clips } ?? false
  }

  /// Whether "Delete After Playhead" would remove anything.
  var canDeleteAfterPlayhead: Bool {
    clipsKeeping(beforeTimeline: CMTimeGetSeconds(currentTime)).map { $0 != clips } ?? false
  }

  /// Drop everything before the playhead: earlier clips go, the clip under the
  /// playhead starts there, and the rest moves up so it starts at zero. One undo
  /// step; the source stays untouched.
  func deleteBeforePlayhead() {
    let t = CMTimeGetSeconds(currentTime)
    guard let kept = clipsKeeping(afterTimeline: t), kept != clips else { return }
    applySequenceEdit(kept, label: "before")
    seek(to: .zero)
  }

  /// Drop everything after the playhead: later clips go, the clip under the
  /// playhead ends there. One undo step.
  func deleteAfterPlayhead() {
    let t = CMTimeGetSeconds(currentTime)
    guard let kept = clipsKeeping(beforeTimeline: t), kept != clips else { return }
    applySequenceEdit(kept, label: "after")
    seek(to: currentTime)
  }

  private func applySequenceEdit(_ kept: [TimelineClip], label: String) {
    applyClipsEdit(kept)
    DiagnosticLogger.shared.log(.debug, .editor, "Deleted \(label) playhead", context: [
      "clips": "\(clips.count)",
      "duration": String(format: "%.2fs", TimelineSequence.duration(clips)),
    ])
  }

  /// The sequence with everything before timeline time `t` removed, or nil when `t`
  /// is not over a piece or nothing of at least `minDuration` would remain.
  private func clipsKeeping(afterTimeline t: TimeInterval) -> [TimelineClip]? {
    guard !isGIF, let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return nil }
    let cut = placement.sourceTime(at: t)
    guard placement.clip.sourceEnd - cut >= TimelineClip.minDuration else { return nil }
    // Below the minimum there is nothing worth cutting: keep the clip as it is.
    let cutsClip = cut - placement.clip.sourceStart >= TimelineClip.minDuration
    let shift = cutsClip ? t : placement.start
    var kept = Array(TimelineSequence.positioned(clips)[placement.index...])
    if cutsClip {
      kept[0].sourceStart = cut
      kept[0].timelineStart = t
    }
    return kept.map { $0.placed(at: ($0.timelineStart ?? 0) - shift) }
  }

  /// The sequence with everything after timeline time `t` removed.
  private func clipsKeeping(beforeTimeline t: TimeInterval) -> [TimelineClip]? {
    guard !isGIF, let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return nil }
    let cut = placement.sourceTime(at: t)
    guard cut - placement.clip.sourceStart >= TimelineClip.minDuration else { return nil }
    var kept = Array(TimelineSequence.positioned(clips)[...placement.index])
    if placement.clip.sourceEnd - cut >= TimelineClip.minDuration {
      kept[kept.count - 1].sourceEnd = cut
    }
    return kept
  }

  // MARK: Move (reorder)

  /// Reorder a clip to an absolute index. Each space stays in its slot, so the
  /// timeline keeps its shape.
  func moveClip(id: UUID, toIndex: Int) {
    guard !isGIF else { return }
    guard let from = clips.firstIndex(where: { $0.id == id }) else { return }
    let target = max(0, min(toIndex, clips.count - 1))
    guard target != from else { return }

    clips = TimelineSequence.moving(from: from, to: target, in: clips)
    recordAction(.moveClip(id: id, fromIndex: from, toIndex: target))
    updateClipActionAvailability()
  }

  /// Nudge a clip one slot left or right.
  func moveClip(id: UUID, by delta: Int) {
    guard let from = clips.firstIndex(where: { $0.id == id }) else { return }
    moveClip(id: id, toIndex: from + delta)
  }

  // MARK: Trim (non-destructive)

  /// Adjust a clip's in/out points within its own source asset.
  ///
  /// The piece stays in place: a new in-point moves its timeline start by the same
  /// amount, so its right edge holds and space opens (or closes) before it; a new
  /// out-point leaves space after it. Bounded by the source and by the neighbouring
  /// pieces, so pieces never overlap.
  func updateClip(id: UUID, sourceStart: TimeInterval? = nil, sourceEnd: TimeInterval? = nil) {
    guard let index = clips.firstIndex(where: { $0.id == id }),
          let placement = placementForClip(id),
          let bounds = TimelineSequence.trimBounds(forClipAt: index, in: clips)
    else { return }
    let old = clips[index]
    guard sourceStart != nil || sourceEnd != nil else { return }

    var newStart = sourceStart ?? old.sourceStart
    var newEnd = sourceEnd ?? old.sourceEnd

    if sourceStart != nil {
      newStart = max(bounds.minSourceStart, min(newStart, newEnd - TimelineClip.minDuration))
    }
    if sourceEnd != nil {
      newEnd = min(bounds.maxSourceEnd, max(newEnd, newStart + TimelineClip.minDuration))
    }

    let new = TimelineClip(
      id: old.id,
      source: old.source,
      sourceDuration: old.sourceDuration,
      sourceStart: newStart,
      sourceEnd: newEnd,
      timelineStart: placement.start + (newStart - old.sourceStart)
    )
    guard new != old else { return }
    clips[index] = new

    // A drag records one entry when it ends, not one per gesture tick.
    if clipTrimOriginal == nil {
      recordAction(.updateClip(old: old, new: new))
    }
    updateClipActionAvailability()
  }

  /// Start a trim drag. Captures the pre-drag clip so the gesture collapses into a
  /// single undo entry.
  func beginClipTrim(id: UUID) {
    clipTrimOriginal = clips.first { $0.id == id }
  }

  func endClipTrim() {
    defer { clipTrimOriginal = nil }
    guard let old = clipTrimOriginal,
          let new = clips.first(where: { $0.id == old.id }),
          new != old
    else { return }
    recordAction(.updateClip(old: old, new: new))
  }

  // MARK: Insert

  /// Where a new video lands: on a clip boundary the playhead sits on, otherwise
  /// right after the clip currently on screen (or before the piece after a space).
  var insertionIndexAtPlayhead: Int {
    let t = CMTimeGetSeconds(currentTime)
    if let gap = gap(atTimeline: t) { return gap.nextIndex }
    guard let placement = placement(atSequence: t) else { return clips.count }
    return abs(t - placement.start) < 0.01 ? placement.index : placement.index + 1
  }

  /// Insert a video file into the sequence. Defaults to the playhead position, which
  /// is what makes "add a clip between the cuts" work. Everything from there on
  /// moves right by its length.
  @discardableResult
  func insertClip(url: URL, at index: Int? = nil) async -> UUID? {
    guard !isGIF else { return nil }
    let loaded = AVAsset(url: url)
    do {
      let assetDuration = try await loaded.load(.duration)
      let seconds = CMTimeGetSeconds(assetDuration)
      guard seconds > TimelineClip.minDuration else {
        DiagnosticLogger.shared.log(.warning, .editor, "Inserted clip rejected (too short)", context: [
          "file": url.lastPathComponent,
        ])
        return nil
      }

      clipAssets[url] = loaded
      let clip = TimelineClip(source: .file(url: url), sourceDuration: seconds)
      let target = max(0, min(index ?? insertionIndexAtPlayhead, clips.count))
      applyClipsEdit(TimelineSequence.inserting(clip, at: target, into: clips))
      selectedClipId = clip.id
      selectedGapStart = nil

      DiagnosticLogger.shared.log(.info, .editor, "Inserted clip", context: [
        "file": url.lastPathComponent,
        "index": "\(target)",
        "duration": String(format: "%.1fs", seconds),
      ])
      updateClipActionAvailability()
      return clip.id
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Failed to load inserted clip duration")
      return nil
    }
  }

  // MARK: Availability

  private func updateClipActionAvailability() {
    guard !isGIF else {
      canSplitAtPlayhead = false
      canDeleteSelectedClip = false
      return
    }

    if let placement = activePlacement {
      let cutPoint = placement.sourceTime(at: CMTimeGetSeconds(currentTime))
      canSplitAtPlayhead = cutPoint - placement.clip.sourceStart >= TimelineClip.minDuration
        && placement.clip.sourceEnd - cutPoint >= TimelineClip.minDuration
    } else {
      canSplitAtPlayhead = false
    }

    canDeleteSelectedClip = clips.count > 1 && targetClip != nil
  }

  /// Currently selected speed segment, if any.
  var selectedSpeedSegment: SpeedSegment? {
    guard let id = selectedSpeedId else { return nil }
    return speedSegments.first { $0.id == id }
  }

  /// Get the active zoom segment at a structural timeline time (enabled segments only).
  func activeZoomSegment(at time: TimeInterval) -> ZoomSegment? {
    ZoomCalculator.activeSegment(at: time, in: zoomSegments)
  }

  /// Get the active zoom segment under a structural timeline time.
  func activeZoomSegment(atTimeline time: TimeInterval) -> ZoomSegment? {
    activeZoomSegment(at: time)
  }

  /// Get any zoom segment at a given time (including disabled - for UI interaction)
  func zoomSegment(at time: TimeInterval) -> ZoomSegment? {
    zoomSegments.filter { $0.contains(time: time) }.last
  }

  /// Get the currently selected zoom segment
  var selectedZoomSegment: ZoomSegment? {
    guard let id = selectedZoomId else { return nil }
    return zoomSegments.first { $0.id == id }
  }

  /// Toggle zoom track visibility
  func toggleZoomTrackVisibility() {
    isZoomTrackVisible.toggle()
  }

  /// Toggle video info sidebar visibility
  func toggleVideoInfoSidebar() {
    isVideoInfoSidebarVisible.toggle()
  }

  /// Toggle the left background sidebar visibility.
  func toggleLeftSidebar() {
    isLeftSidebarVisible.toggle()
  }

  /// Activate a left rail entry. Tapping the visible panel's icon collapses the
  /// sidebar; tapping another entry expands it with that panel.
  func selectLeftSidebarPanel(_ panel: VideoEditorLeftSidebarPanel) {
    if isLeftSidebarVisible && leftSidebarPanel == panel {
      isLeftSidebarVisible = false
    } else {
      leftSidebarPanel = panel
      isLeftSidebarVisible = true
    }
  }

  // MARK: - Export Settings Methods

  /// Update export settings and recalculate file size
  func updateExportSettings(_ settings: ExportSettings) {
    exportSettings = settings
    syncPlayerAudioWithExportSettings()
    recalculateEstimatedFileSize()
  }

  /// Recalculate estimated file size based on current settings
  func recalculateEstimatedFileSize(immediate: Bool = false) {
    guard !isPerformanceWorkClosed else { return }
    estimateRevision &+= 1
    let revision = estimateRevision
    estimateTask?.cancel()
    estimateTask = Task { [weak self] in
      if !immediate {
        do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
      }
      guard !Task.isCancelled, let self else { return }
      if cachedSourceFileSize == nil {
        if sourceSizeTask == nil {
          let access = SandboxFileAccessManager.shared.beginAccessingURL(sourceURL)
          sourceSizeTask = Task.detached {
            defer { access.stop() }
            let attrs = try? FileManager.default.attributesOfItem(atPath: access.url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value
          }
        }
        let sourceSnapshot = sourceURL
        let size = await sourceSizeTask?.value
        guard !Task.isCancelled, estimateRevision == revision, sourceURL == sourceSnapshot else { return }
        cachedSourceFileSize = size
        if size == nil { sourceSizeTask = nil }
      }
      guard !Task.isCancelled, estimateRevision == revision else { return }
      let size = calculateEstimatedFileSize(sourceSize: cachedSourceFileSize ?? 0)
      if estimatedFileSize != size { estimatedFileSize = size }
    }
  }

  /// Formula runs against the fully stored latest recipe; filesystem I/O is cached.
  private func calculateEstimatedFileSize(sourceSize: Int64) -> Int64 {
    let interval = PerfSignpost.VideoEditor.beginInterval("Estimate")
    defer { PerfSignpost.VideoEditor.endInterval(interval) }
    guard sourceSize > 0 else { return 0 }

    // GIF mode: estimate based on pixel ratio
    if isGIF {
      let exportSize = exportSettings.exportSize(from: naturalSize)
      let originalPixels = naturalSize.width * naturalSize.height
      let newPixels = exportSize.width * exportSize.height
      let pixelRatio = originalPixels > 0 ? newPixels / originalPixels : 1.0
      let estimated = Double(sourceSize) * pixelRatio
      return Int64(max(estimated, 1024))
    }

    let sourceDuration = CMTimeGetSeconds(duration)
    guard sourceDuration > 0 else { return 0 }

    // Whole sequence after trim, deletions, and speed scaling.
    let outputSeconds = sequenceMap.outputDuration

    // GIF: driven by its own pixels and frame count, not the source's bitrate.
    if exportSettings.format.isGIF {
      return VideoEditorGIFOutput.estimatedFileSize(
        videoSize: outputCanvasSize,
        duration: outputSeconds,
        quality: exportSettings.quality
      )
    }

    // Audio only: AAC from the M4A preset runs near 256 kbit/s whatever the picture was.
    if exportSettings.format.isAudioOnly {
      guard exportSettings.shouldIncludeAudio else { return 0 }
      return Int64(max(outputSeconds * 32_000, 1024))
    }
    let trimRatio = outputSeconds / sourceDuration

    // Calculate dimension ratio (including background padding)
    let exportSize = exportSettings.exportSize(from: naturalSize)
    let originalPixels = naturalSize.width * naturalSize.height

    // Include background padding in canvas size calculation
    let canvasWidth: CGFloat
    let canvasHeight: CGFloat
    if backgroundStyle != .none, backgroundPadding > 0 {
      canvasWidth = exportSize.width + (backgroundPadding * 2)
      canvasHeight = exportSize.height + (backgroundPadding * 2)
    } else {
      canvasWidth = exportSize.width
      canvasHeight = exportSize.height
    }
    let canvasPixels = canvasWidth * canvasHeight
    let dimensionRatio = originalPixels > 0 ? canvasPixels / originalPixels : 1.0

    // Apply quality multiplier
    let qualityMultiplier = Double(exportSettings.quality.bitrateMultiplier)

    // Audio adjustment (rough estimate: audio is ~10% of file)
    let audioMultiplier = switch exportSettings.audioMode {
    case .mute: 0.9 // Remove audio portion
    case .keep, .custom: 1.0
    }

    // Primary estimate
    let estimated = Double(sourceSize) * trimRatio * dimensionRatio * qualityMultiplier * audioMultiplier

    return Int64(max(estimated, 1024)) // Minimum 1KB
  }

  // MARK: - Private Methods

  /// Apply a preview rate consistently to AVPlayer's persistent resume rate and its
  /// current transport. `defaultRate` matters whenever AVPlayer starts or resumes
  /// playback through `play()` (including after an item handoff).
  private func applyPreviewRate(_ rate: Float, startPlayback: Bool) {
    let targetRate = rate.isFinite && rate > 0 ? rate : 1.0
    player.defaultRate = targetRate

    if startPlayback || player.rate == 0 {
      player.play()
    } else if abs(player.rate - targetRate) > 0.001 {
      player.rate = targetRate
    }
  }

  /// Prepare source-item ranges once on the main actor. Rate changes are then
  /// driven by AVPlayer callbacks on a separate serial queue, so a busy SwiftUI
  /// render cannot leave the outgoing speed active past its authored end.
  @discardableResult
  private func refreshPreviewRateSchedule() -> Int? {
    guard let previewRateController else { return nil }

    var sourceSpans: [VideoEditorPreviewRateController.Span] = []
    if speedPreviewItem !== player.currentItem,
       let activeClipId,
       let placement = placementForClip(activeClipId) {
      sourceSpans = sequenceMap.spans.compactMap { span in
        let start = max(span.seqStart, placement.start)
        let end = min(span.seqEnd, placement.end)
        guard end - start > 0.000_001 else { return nil }
        return VideoEditorPreviewRateController.Span(
          start: placement.sourceTime(at: start),
          end: placement.sourceTime(at: end),
          rate: Float(span.rate)
        )
      }
    }

    return previewRateController.configure(
      spans: sourceSpans,
      item: player.currentItem,
      enabled: isPlaying && internalSeekToken == nil && !handoffSeekInFlight,
      wantsPlayback: isPlaying
    )
  }

  private func setupTimeObserver() {
    if let timeObserver {
      player.removeTimeObserver(timeObserver)
    }
    timeObserverGeneration += 1
    let generation = timeObserverGeneration
    lastTimeObserverUpdate = 0

    let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: interval,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self,
              self.timeObserverGeneration == generation,
              !self.playbackState.isScrubbing,
              !self.speedPreviewIsPreparing
        else { return }
        // A handoff seek is landing; the reported time is still the outgoing
        // clip's coordinates.
        guard !self.handoffSeekInFlight,
              self.internalSeekToken == nil
        else { return }
        // A time callback may have waited behind other main-queue work. Use the
        // player's latest position so stale callbacks can't move the playhead or
        // speed rate backward after the transport has already crossed a boundary.
        let latestItemTime = self.player.currentTime()
        guard latestItemTime.isNumeric else { return }
        // AVPlayer's interval is measured in source time. At 8x, a 30 fps
        // interval can publish the whole editor over 200 times per wall second.
        // Throttle against wall time only above normal speed: at 1x the ticks
        // arrive every ~33 ms with jitter, and a strict 1/30 s gate dropped every
        // other one, so the playhead moved at 15 Hz and trailed the picture and
        // the sounds by up to 66 ms.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - self.lastTimeObserverUpdate >= Self.playheadMinimumTickInterval else { return }
        self.lastTimeObserverUpdate = now
        self.handlePlaybackTick(itemTime: CMTimeGetSeconds(latestItemTime))
      }
    }
  }

  /// Shortest wall time between two playhead updates (a 30 Hz tick, minus jitter).
  nonisolated static let playheadMinimumTickInterval: TimeInterval = 0.75 / 30.0

  /// Periodic playback tick. `itemTime` is in the ACTIVE source asset's coordinates,
  /// so it has to be folded back onto the sequence axis before it reaches the playhead.
  func handlePlaybackTick(itemTime: Double) {
    guard !speedPreviewIsPreparing else { return }
    if speedPreviewItem === player.currentItem {
      if itemTime >= sequenceMap.outputDuration - 0.01 {
        pauseAtPendingPosition()
        seek(to: .zero)
        return
      }
      if let time = timelineTime(atPreviewOutput: itemTime) {
        playbackState.setCurrentTime(time)
        updateClipActionAvailability()
      }
      return
    }
    guard let placement = placementForClip(activeClipId) else {
      // The sequence changed under us (clip deleted or reordered mid-playback).
      seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
      return
    }

    let clip = placement.clip

    // While a handoff seek is in flight the observer still reports the previous
    // clip's item time, which belongs to the old coordinate range. Acting on it
    // would evaluate the old position against the new clip and could end the
    // sequence prematurely (e.g. after reordering so a clip whose range reaches
    // the asset end plays first).
    guard itemTime >= clip.sourceStart - 0.05 else { return }

    let sequenceTime = placement.sequenceTime(atSource: itemTime)

    // Reached this clip's out-point — hand off to the next one.
    if itemTime >= clip.sourceEnd - 0.01 {
      advanceToClip(after: placement)
      return
    }

    playbackState.setCurrentTime(CMTime(seconds: sequenceTime, preferredTimescale: 600))
    updateClipActionAvailability()
  }

  /// Continue into the clip after `placement`, or stop and rewind at the end of the
  /// sequence.
  private func advanceToClip(after placement: TimelineSequence.Placement) {
    previewRateController?.setEnabled(false)
    player.pause()
    let nextIndex = placement.index + 1
    guard nextIndex < clips.count else {
      pauseAtPendingPosition()
      seek(to: .zero)
      return
    }

    let next = clips[nextIndex]
    let nextId = next.id
    let nextTime = placementForClip(nextId)?.start
      ?? CMTimeGetSeconds(currentTime)
    activeClipId = nextId
    activateItemIfNeeded(for: next)
    // The seek completes asynchronously; until it lands, ticks and end
    // notifications still report the outgoing clip's coordinates.
    let handoffToken = UUID()
    handoffSeekToken = handoffToken
    handoffSeekInFlight = true
    let rateGeneration = refreshPreviewRateSchedule()
    let rateController = previewRateController
    if let rateGeneration {
      rateController?.awaitSeekLanding(at: next.sourceStart, ifGeneration: rateGeneration)
    }
    player.seek(
      to: CMTime(seconds: next.sourceStart, preferredTimescale: 600),
      toleranceBefore: Self.seekToleranceBefore(for: next.sourceStart),
      toleranceAfter: .zero
    ) { [weak self, weak rateController] finished in
      if finished, let rateGeneration {
        rateController?.resumeAfterSeek(ifGeneration: rateGeneration)
      }
      Task { @MainActor [weak self] in
        // A user seek or a newer handoff can supersede this completion. Only the
        // owner of the current token may release the handoff gate or restart playback.
        guard let self, handoffSeekToken == handoffToken else { return }
        handoffSeekToken = nil
        setupTimeObserver()
        handoffSeekInFlight = false
        refreshPreviewRateSchedule()
        guard activeClipId == nextId else { return }
        guard finished else {
          pause()
          return
        }
        guard isPlaying else { return }

        // The independent completion normally resumed playback already. If
        // AVPlayer stayed paused, preserve the user's Play intent here as well.
        if player.rate == 0 {
          applyPreviewRate(
            currentPreviewRate(at: CMTime(seconds: nextTime, preferredTimescale: 600)),
            startPlayback: true
          )
        }
      }
    }
  }

  private static func loadZoomTransitionDuration() -> TimeInterval {
    guard let stored = UserDefaults.standard.object(
      forKey: PreferencesKeys.videoEditorZoomTransitionDuration
    ) as? Double else {
      return ZoomCalculator.defaultTransitionDuration
    }

    return ZoomCalculator.clampTransitionDuration(stored)
  }

  private func setupEndObserver() {
    // Observe every item, not just the one loaded at setup: the player swaps items
    // whenever the sequence crosses into a different source asset.
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      MainActor.assumeIsolated {
        guard let self else { return }
        // A transport seek is already repositioning playback — end notifications
        // delivered in this window belong to the previous position or clip.
        guard !self.handoffSeekInFlight,
              self.internalSeekToken == nil
        else { return }
        guard let item = notification.object as? AVPlayerItem, item === self.player.currentItem else { return }
        if self.speedPreviewItem === item {
          // This notification is delivered on the main queue and may be stale by
          // the time it runs. The periodic observer can already have rewound the
          // preview, or the user may have resumed playback from the beginning.
          // Only rewind while this item is still parked at the end of its output.
          let itemTime = CMTimeGetSeconds(self.player.currentTime())
          let previewDuration = self.sequenceMap.outputDuration
          guard itemTime.isFinite,
                previewDuration.isFinite,
                previewDuration > 0,
                itemTime >= previewDuration - 0.1
          else { return }
          self.pauseAtPendingPosition()
          self.seek(to: .zero)
          return
        }
        // Consecutive clips from one asset share an item, so an end notification
        // can arrive after the playhead already moved into a later clip. Only
        // honor it while the item is genuinely still parked at its end AND the
        // clip on screen is the one whose material reaches that end; otherwise
        // the periodic tick owns the handoff and this notification is stale.
        let itemTime = CMTimeGetSeconds(self.player.currentTime())
        let itemDuration = CMTimeGetSeconds(item.duration)
        guard let placement = self.placementForClip(self.activeClipId),
              itemTime >= itemDuration - 0.1,
              placement.clip.sourceEnd >= placement.clip.sourceDuration - 0.05
        else { return }
        self.advanceToClip(after: placement)
      }
    }
  }

  private func setupChangeTracking() {
    // Track trim and mute changes
    $isMuted
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        self?.updateHasUnsavedChanges()
        self?.recalculateEstimatedFileSize()
      }
      .store(in: &cancellables)

    // Segment and clip downstream work runs in didSet, after storage and cache
    // invalidation. @Published sinks run in willSet and would see the old recipe.

    // Track background changes
    Publishers.CombineLatest4($backgroundStyle, $backgroundPadding, $backgroundShadowIntensity, $backgroundCornerRadius)
      .dropFirst(4)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _, _, _, _ in
        self?.updateHasUnsavedChanges()
        self?.recalculateEstimatedFileSize()
      }
      .store(in: &cancellables)

    // Track export settings changes for file size estimation
    $exportSettings
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        self?.updateHasUnsavedChanges()
        self?.recalculateEstimatedFileSize()
      }
      .store(in: &cancellables)
  }

  private func updateHasUnsavedChanges(currentZoomSegments: [ZoomSegment]? = nil) {
    // GIF mode: only track dimension changes
    if isGIF {
      let dimensionChanged = exportSettings.dimensionPreset != initialExportSettings.dimensionPreset
        || exportSettings.customWidth != initialExportSettings.customWidth
        || exportSettings.customHeight != initialExportSettings.customHeight
      if hasUnsavedChanges != dimensionChanged { hasUnsavedChanges = dimensionChanged }
      return
    }

    // Trim now lives inside the clip sequence, so `clipsChanged` covers it.
    let clipsChanged = clips != initialClips
    let muteChanged = isMuted != initialIsMuted
    // Use passed segments if available, otherwise read from self
    let segments = currentZoomSegments ?? zoomSegments
    let zoomsChanged = segments != initialZoomSegments
    let speedsChanged = speedSegments != initialSpeedSegments
    // Background changes
    let bgStyleChanged = backgroundStyle != initialBackgroundStyle
    let bgPaddingChanged = backgroundPadding != initialBackgroundPadding
    let bgShadowChanged = backgroundShadowIntensity != initialBackgroundShadowIntensity
    let bgCornerChanged = backgroundCornerRadius != initialBackgroundCornerRadius
    let backgroundChanged = bgStyleChanged || bgPaddingChanged || bgShadowChanged || bgCornerChanged
    let exportSettingsChanged = exportSettings != initialExportSettings
    let soundsChanged = soundClips != initialSoundClips || laneMix != initialLaneMix
    let changed = clipsChanged || muteChanged || zoomsChanged || speedsChanged
      || backgroundChanged || exportSettingsChanged || soundsChanged
    if hasUnsavedChanges != changed { hasUnsavedChanges = changed }
  }

  private func formatTime(_ time: CMTime) -> String {
    let totalSeconds = Int(CMTimeGetSeconds(time))
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60

    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    } else {
      return String(format: "%02d:%02d", minutes, seconds)
    }
  }

  // MARK: - Background Image Caching (Performance)

  /// Handle background style changes - load and cache images
  private func handleBackgroundStyleChange() {
    DiagnosticLogger.shared.log(.debug, .editor, "Background style changed", context: ["style": "\(backgroundStyle)"])
    switch backgroundStyle {
    case .wallpaper(let url), .blurred(let url):
      loadBackgroundImage(from: url)
    default:
      cachedBackgroundImage = nil
      cachedBlurredImage = nil
      loadingBackgroundURL = nil
    }
  }

  /// Load and cache background image using SystemWallpaperManager
  private func loadBackgroundImage(from url: URL) {
    loadingBackgroundURL = url

    SystemWallpaperManager.shared.loadPreviewImage(for: url) { [weak self] image in
      Task { @MainActor in
        guard let self else { return }
        // Race condition guard: only apply if still loading this URL
        guard self.loadingBackgroundURL == url else { return }

        self.cachedBackgroundImage = image
        self.loadingBackgroundURL = nil

        // Pre-compute blur if needed
        if case .blurred = self.backgroundStyle {
          self.cachedBlurredImage = self.applyGaussianBlur(
            to: image,
            radius: WallpaperQualityConfig.blurRadius
          )
        } else {
          self.cachedBlurredImage = nil
        }
      }
    }
  }

  private func loadRecordingMetadata() {
    guard !isGIF else {
      recordingMetadata = nil
      autoFocusPaths = [:]
      autoFocusPathInputs = [:]
      return
    }

    if let restoredSessionData {
      recordingMetadata = restoredSessionData.recordingMetadata
    } else {
      recordingMetadata = Self.loadRecordingMetadata(for: sourceURL, originalURL: originalURL)
    }
    // A project brings its pointer track with it (cursor.json).
    if recordingMetadata?.mouseSamples.isEmpty ?? true, let cursor = project?.cursorMetadata() {
      recordingMetadata = cursor
    }

    metadataRevision = UUID()
    autoFocusPathInputs = [:]
    rebuildAutoFocusPaths(for: zoomSegments)
  }

  private func rebuildAutoFocusPaths(for segments: [ZoomSegment]) {
    guard !isPerformanceWorkClosed else { return }
    let inputs = Dictionary(uniqueKeysWithValues: segments.filter(\.isAutoMode).map {
      ($0.id, AutoFocusPathInput(segment: $0))
    })
    guard inputs != autoFocusPathInputs else { return }
    PerfSignpost.VideoEditor.event("AutoFocusRequested")
    autoFocusPathInputs = inputs
    autoFocusRequestRevision &+= 1
    let revision = autoFocusRequestRevision
    autoFocusBuildTask?.cancel()
    guard let metadata = recordingMetadata, !metadata.mouseSamples.isEmpty, !inputs.isEmpty else {
      if !autoFocusPaths.isEmpty {
        autoFocusPaths = [:]
        autoFocusPathRevision &+= 1
        scheduleMappedAutoFocusPaths()
      }
      return
    }
    let token = metadataRevision
    let worker = autoFocusWorker
    autoFocusBuildTask = Task { [weak self] in
      // Cancel superseded requests before they enter the worker queue.
      await Task.yield()
      guard !Task.isCancelled else { return }
      let paths = await worker.paths(for: segments, metadata: metadata, metadataRevision: token)
      guard !Task.isCancelled, let self, self.autoFocusRequestRevision == revision else { return }
      self.autoFocusPaths = paths
      self.autoFocusPathRevision &+= 1
      self.scheduleMappedAutoFocusPaths()
    }
  }

  private func scheduleMappedAutoFocusPaths() {
    guard !isPerformanceWorkClosed else { return }
    mappedAutoFocusBuildTask?.cancel()
    guard !autoFocusPaths.isEmpty else {
      if !mappedAutoFocusPaths.isEmpty {
        mappedAutoFocusPaths = [:]
        autoFocusPathRevision &+= 1
      }
      return
    }
    let sourceRevision = autoFocusPathRevision
    let layoutRevision = timelineLayoutRevision
    PerfSignpost.VideoEditor.event("AutoFocusRemapRequested")
    let paths = autoFocusPaths
    let layout = placements
    let worker = autoFocusWorker
    mappedAutoFocusBuildTask = Task { [weak self] in
      let mapped = await worker.timelinePaths(paths, placements: layout)
      guard !Task.isCancelled, let self,
            self.autoFocusPathRevision == sourceRevision,
            self.timelineLayoutRevision == layoutRevision else { return }
      self.mappedAutoFocusPaths = mapped
      PerfSignpost.VideoEditor.event("AutoFocusRemapInstalled")
      self.autoFocusPathRevision &+= 1
    }
  }

  /// Capture metadata alongside the recipe before awaiting. The worker returns
  /// exact source paths without installing them into the changing authoring state.
  func awaitExactAutoFocusPaths(
    for segments: [ZoomSegment], metadata: RecordingMetadata?
  ) async -> [UUID: [AutoFocusCameraSample]] {
    guard let metadata else { return [:] }
    return await autoFocusWorker.paths(
      for: segments, metadata: metadata, metadataRevision: metadataRevision
    )
  }

  func cancelPendingPerformanceWork() {
    isPerformanceWorkClosed = true
    speedPreviewRevision &+= 1
    estimateRevision &+= 1
    speedTrackDragInProgress = false
    speedTrackDragDidChange = false
    autoFocusBuildTask?.cancel()
    mappedAutoFocusBuildTask?.cancel()
    autoFocusRequestRevision &+= 1
    estimateTask?.cancel()
    sourceSizeTask?.cancel()
    speedPreviewBuildTask?.cancel()
    for entry in soundRenderTasks.values { entry.task.cancel() }
    soundRenderTasks.removeAll()
  }

  /// Apply Gaussian blur to image (computed once, reused during render)
  private func applyGaussianBlur(to image: NSImage?, radius: CGFloat) -> NSImage? {
    guard let image,
          let tiffData = image.tiffRepresentation,
          let ciImage = CIImage(data: tiffData) else { return nil }

    let filter = CIFilter(name: "CIGaussianBlur")
    filter?.setValue(ciImage, forKey: kCIInputImageKey)
    filter?.setValue(radius, forKey: kCIInputRadiusKey)

    guard let output = filter?.outputImage else { return nil }
    let croppedOutput = output.cropped(to: ciImage.extent)

    let rep = NSCIImageRep(ciImage: croppedOutput)
    let blurred = NSImage(size: rep.size)
    blurred.addRepresentation(rep)
    return blurred
  }
}
