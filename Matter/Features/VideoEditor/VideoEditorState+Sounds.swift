//
//  VideoEditorState+Sounds.swift
//  Matter
//
//  The Sounds lane's model work: where each sound lands once the video is cut
//  (see `VideoEditorSoundClip` for the rule), the edits the lane and its
//  inspector make, and the Sound Studio renders behind a preset.
//

import AVFoundation
import Combine
import Foundation

/// Why the sound library sheet is open.
enum VideoEditorSoundLibraryRequest: Identifiable, Equatable {
  /// Add the chosen sound at a timeline time.
  case add(atSequence: TimeInterval)
  /// Swap the file of a sound (and, by default, of every clip using the same sound).
  case replace(soundID: String)

  var id: String {
    switch self {
    case .add(let time): "add-\(time)"
    case .replace(let id): "replace-\(id)"
    }
  }
}

/// A sound rendered with its preset and boost, cached in the project.
struct VideoEditorRenderedSound: Equatable {
  let key: String
  let url: URL
  let duration: TimeInterval
}

extension VideoEditorState {
  var hasSoundClips: Bool {
    !soundClips.isEmpty
  }

  var selectedSound: VideoEditorSoundClip? {
    guard let selectedSoundId else { return nil }
    return soundClips.first { $0.id == selectedSoundId }
  }

  var effectSounds: [VideoEditorSoundClip] {
    soundClips.filter { !$0.isMusic }
  }

  var musicSounds: [VideoEditorSoundClip] {
    soundClips.filter(\.isMusic)
  }

  // MARK: - Time

  /// Timeline (sequence) time the sound starts at, or nil when its frame is
  /// trimmed away / it starts after the video ends.
  func soundSequenceStart(for clip: VideoEditorSoundClip) -> TimeInterval? {
    switch clip.anchor {
    case .source:
      guard let placement = placements.first(where: {
        $0.clip.isPrimary && $0.clip.contains(sourceTime: clip.start)
      }) else { return nil }
      return placement.sequenceTime(atSource: clip.start)
    case .output:
      let map = sequenceMap
      guard clip.start < map.outputDuration else { return nil }
      return map.toSequence(clip.start)
    }
  }

  /// Output (exported) time the sound starts at.
  func soundOutputStart(for clip: VideoEditorSoundClip) -> TimeInterval? {
    switch clip.anchor {
    case .source:
      return soundSequenceStart(for: clip).map { sequenceMap.toOutput($0) }
    case .output:
      return clip.start < sequenceMap.outputDuration ? clip.start : nil
    }
  }

  /// How long the sound plays: its render when it has one, else the file.
  func soundDuration(for clip: VideoEditorSoundClip) -> TimeInterval {
    if !clip.playsOriginalFile, let rendered = renderedSounds[clip.id] {
      return rendered.duration
    }
    return clip.duration
  }

  /// The stretch of the timeline the sound covers, for drawing.
  func soundSequenceRange(for clip: VideoEditorSoundClip) -> ClosedRange<TimeInterval>? {
    guard let outputStart = soundOutputStart(for: clip) else { return nil }
    let map = sequenceMap
    let outputEnd = min(map.outputDuration, outputStart + max(0.001, soundDuration(for: clip)))
    let start = map.toSequence(outputStart)
    return start ... max(start, map.toSequence(outputEnd))
  }

  /// The file the composition plays for a clip.
  func soundFileURL(for clip: VideoEditorSoundClip) -> URL? {
    guard let project else { return nil }
    if !clip.playsOriginalFile, let rendered = renderedSounds[clip.id] {
      return rendered.url
    }
    return project.fileURL(for: clip)
  }

  /// Every sound that plays, at its output time. Muted sounds are laid too
  /// (at volume 0), so muting never rebuilds the composition.
  func soundPlacements() -> [VideoEditorSoundPlacement] {
    soundClips.compactMap { clip in
      guard let start = soundOutputStart(for: clip), let url = soundFileURL(for: clip) else { return nil }
      return VideoEditorSoundPlacement(clipID: clip.id, url: url, outputStart: start)
    }
  }

  var soundGains: [String: VideoEditorSoundComposer.Gain] {
    let effectTriggers = soundEffectTriggers()
    var videoTriggers: [ClosedRange<TimeInterval>]?
    let mix = laneMix
    return Dictionary(uniqueKeysWithValues: soundClips.map { clip in
      // Each lane's header level and mute scale its clips.
      let volume = clip.mixVolume * (clip.isMusic ? mix.musicGain : mix.soundsGain)
      var gain = VideoEditorSoundComposer.Gain(volume: volume, fadeIn: clip.fadeIn, fadeOut: clip.fadeOut)
      if clip.isMusic, clip.ducking.isEnabled {
        var triggers = effectTriggers
        if clip.ducking.followsVideoAudio {
          if videoTriggers == nil { videoTriggers = videoAudioTriggers() }
          triggers += videoTriggers ?? []
        }
        gain.envelope = VideoEditorDuckingPlanner.envelope(triggers: triggers, ducking: clip.ducking)
      }
      return (clip.id, gain)
    })
  }

  // MARK: - Ducking

  /// Output-time spans of the sound effects that are heard.
  func soundEffectTriggers() -> [ClosedRange<TimeInterval>] {
    effectSounds.compactMap { clip in
      guard !clip.isMuted, clip.volume > 0.001, let start = soundOutputStart(for: clip) else { return nil }
      return start ... start + max(0.01, soundDuration(for: clip))
    }
  }

  /// Output-time spans where the recording's own audio is loud (voice, system
  /// sound), from the waveform the audio lane reads. Nothing until it is read.
  func videoAudioTriggers() -> [ClosedRange<TimeInterval>] {
    let map = sequenceMap
    var triggers: [ClosedRange<TimeInterval>] = []
    for placement in placements {
      let url = placement.clip.url ?? editingSourceURL
      guard let peaks = waveformCache.peaks(for: url) else {
        waveformCache.ensureLoaded(for: url)
        continue
      }
      let regions = VideoEditorDuckingPlanner.loudRegions(
        peaks: peaks,
        bucketsPerSecond: VideoEditorWaveformCache.bucketsPerSecond
      )
      for region in regions {
        let from = max(region.lowerBound, placement.clip.sourceStart)
        let to = min(region.upperBound, placement.clip.sourceEnd)
        guard to > from else { continue }
        triggers.append(
          map.toOutput(placement.sequenceTime(atSource: from)) ... map.toOutput(placement.sequenceTime(atSource: to))
        )
      }
    }
    return triggers
  }

  /// The music's ducking envelope, for the Music lane.
  func duckingEnvelope(for clip: VideoEditorSoundClip) -> [VideoEditorDuckingPlanner.Point] {
    soundGains[clip.id]?.envelope ?? []
  }

  /// Re-mix when a waveform the ducking needs has been read.
  func observeDuckingWaveforms() {
    guard project != nil, duckingPeaksCancellable == nil else { return }
    duckingPeaksCancellable = waveformCache.$peaks
      .dropFirst()
      .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, musicSounds.contains(where: { $0.ducking.isEnabled && $0.ducking.followsVideoAudio }) else {
          return
        }
        syncPlayerAudioWithExportSettings()
      }
  }

  func setDucking(id: String, coalescingKey: String? = nil, _ change: (inout VideoEditorDucking) -> Void) {
    updateSound(id: id, coalescingKey: coalescingKey.map { "ducking-\($0)" }) { clip in
      change(&clip.ducking)
      clip.ducking = clip.ducking.clamped
    }
  }

  /// What forces a new composition: which files sit where. Volume, mute and
  /// fades are left out (they are mix parameters); a preset change rebuilds
  /// when its render lands.
  static func soundLayoutSignature(_ clips: [VideoEditorSoundClip]) -> [String] {
    clips.map { clip in
      "\(clip.id)|\(clip.file)|\(clip.anchor.rawValue)|\(clip.start)|\(clip.playsOriginalFile)"
    }
  }

  // MARK: - Editing

  /// Select a sound (⇧/⌘-click extends the selection). Selecting a sound
  /// clears the zoom and speed selection, so ⌫ deletes what was clicked last.
  func selectSound(id: String?, extending: Bool = false) {
    guard let id else {
      clearSoundSelection()
      return
    }
    if extending {
      // ⇧/⌘-click: add or remove one sound, keep the rest.
      var ids = selectedSoundIds
      if let primary = selectedSoundId { ids.insert(primary) }
      if ids.contains(id) {
        ids.remove(id)
        selectedSoundId = ids.contains(selectedSoundId ?? "") ? selectedSoundId : ids.first
      } else {
        ids.insert(id)
        selectedSoundId = id
      }
      selectedSoundIds = ids
    } else {
      if selectedSoundId != id { selectedSoundId = id }
      if selectedSoundIds != [id] { selectedSoundIds = [id] }
    }
    if selectedZoomId != nil { selectedZoomId = nil }
    if selectedSpeedId != nil { selectedSpeedId = nil }
  }

  var hasSoundSelection: Bool {
    selectedSoundId != nil || !selectedSoundIds.isEmpty
  }

  func selectAllSoundEffects() {
    let ids = Set(effectSounds.map(\.id))
    selectedSoundIds = ids
    if selectedSoundId == nil || !ids.contains(selectedSoundId ?? "") { selectedSoundId = effectSounds.first?.id }
    if selectedZoomId != nil { selectedZoomId = nil }
    if selectedSpeedId != nil { selectedSpeedId = nil }
  }

  /// Select the sounds whose blocks fall between two timeline times (a
  /// marquee), adding to the selection when `extending`.
  func selectSounds(inSequence range: ClosedRange<TimeInterval>, music: Bool, extending: Bool) {
    let hit = soundClips.filter { clip in
      guard clip.isMusic == music, let span = soundSequenceRange(for: clip) else { return false }
      return span.lowerBound <= range.upperBound && span.upperBound >= range.lowerBound
    }.map(\.id)
    var ids = extending ? selectedSoundIds.union([selectedSoundId].compactMap { $0 }) : []
    ids.formUnion(hit)
    selectedSoundIds = ids
    selectedSoundId = hit.first ?? (ids.contains(selectedSoundId ?? "") ? selectedSoundId : ids.first)
    if !ids.isEmpty {
      if selectedZoomId != nil { selectedZoomId = nil }
      if selectedSpeedId != nil { selectedSpeedId = nil }
    }
  }

  func clearSoundSelection() {
    if selectedSoundId != nil { selectedSoundId = nil }
    if !selectedSoundIds.isEmpty { selectedSoundIds = [] }
  }

  /// The selected sounds, the one clicked last first.
  var selectedSounds: [VideoEditorSoundClip] {
    var ids = selectedSoundIds
    if let selectedSoundId { ids.insert(selectedSoundId) }
    return soundClips.filter { ids.contains($0.id) }
      .sorted { lhs, rhs in lhs.id == selectedSoundId && rhs.id != selectedSoundId }
  }

  func isSoundSelected(_ id: String) -> Bool {
    id == selectedSoundId || selectedSoundIds.contains(id)
  }

  /// Volume for every selected sound at once (one undo step per drag).
  func setSelectedSoundsVolume(_ volume: Double) {
    let ids = Set(selectedSounds.map(\.id))
    guard !ids.isEmpty else { return }
    let clips = soundClips.map { clip -> VideoEditorSoundClip in
      guard ids.contains(clip.id) else { return clip }
      var copy = clip
      copy.volume = min(VideoEditorSoundClip.volumeRange.upperBound, max(0, volume))
      return copy
    }
    commitSoundClips(clips, coalescingKey: "volume-selection")
  }

  /// Mute (or unmute, when all already are) every selected sound.
  func toggleSelectedSoundsMuted() {
    let selected = selectedSounds
    guard !selected.isEmpty else { return }
    let mute = !selected.allSatisfy(\.isMuted)
    let ids = Set(selected.map(\.id))
    commitSoundClips(soundClips.map { clip in
      guard ids.contains(clip.id) else { return clip }
      var copy = clip
      copy.isMuted = mute
      return copy
    })
  }

  func deleteSelectedSounds() {
    let ids = Set(selectedSounds.map(\.id))
    guard !ids.isEmpty else { return }
    clearSoundSelection()
    commitSoundClips(soundClips.filter { !ids.contains($0.id) })
  }

  /// Clips that use the same sound as `id`: the same file, or the same name
  /// and kind (the recorder writes one file per click, all named "Click").
  func soundsSharingSound(with id: String) -> [VideoEditorSoundClip] {
    guard let source = soundClips.first(where: { $0.id == id }) else { return [] }
    return soundClips.filter { clip in
      clip.anchor == source.anchor
        && (clip.file == source.file || (clip.kind == source.kind && clip.name == source.name))
    }
  }

  func selectAllSharingSound(with id: String) {
    let ids = Set(soundsSharingSound(with: id).map(\.id))
    guard !ids.isEmpty else { return }
    selectedSoundIds = ids
    selectedSoundId = id
  }

  /// Swap a sound's file for `url` (copied into the project): in this clip only,
  /// or in every clip sharing the sound. Start, volume, preset and fades stay;
  /// the name becomes the new sound's. One undo step.
  @discardableResult
  func replaceSound(id: String, with url: URL, onlyThisClip: Bool, name: String? = nil) throws -> Int {
    let targets = Set((onlyThisClip ? soundClips.filter { $0.id == id } : soundsSharingSound(with: id)).map(\.id))
    guard !targets.isEmpty else { return 0 }
    let (file, duration) = try copyAudioIntoProject(url, folder: "sounds")
    let newName = name ?? url.deletingPathExtension().lastPathComponent
    let clips = soundClips.map { clip -> VideoEditorSoundClip in
      guard targets.contains(clip.id) else { return clip }
      var copy = clip
      copy.file = file
      copy.duration = duration
      copy.name = newName
      return copy
    }
    commitSoundClips(clips)
    return targets.count
  }

  // MARK: - Adding audio

  enum AddAudioError: LocalizedError {
    case noProject
    case unreadable(String)

    var errorDescription: String? {
      switch self {
      case .noProject: L10n.VideoProject.addAudioNeedsProject
      case .unreadable(let name): L10n.VideoProject.unreadableAudio(name)
      }
    }
  }

  /// A music bed from any audio file: copied into the project, at 0 on the
  /// finished video, with fades and ducking.
  @discardableResult
  func addMusic(from url: URL) throws -> VideoEditorSoundClip {
    let (file, duration) = try copyAudioIntoProject(url, folder: "music")
    let clip = VideoEditorSoundClip(
      name: url.deletingPathExtension().lastPathComponent,
      kind: "music",
      file: file,
      start: 0,
      anchor: .output,
      duration: duration,
      volume: 0.5,
      fadeIn: min(1, duration / 4),
      fadeOut: min(2, duration / 4)
    )
    commitSoundClips(soundClips + [clip])
    selectSound(id: clip.id)
    return clip
  }

  /// A sound effect from any audio file, at the playhead. On the recording it
  /// follows its frame; over a space or an inserted video it keeps its time.
  @discardableResult
  func addSound(
    from url: URL,
    atSequence time: TimeInterval,
    name: String? = nil,
    kind: String = "sound"
  ) throws -> VideoEditorSoundClip {
    let (file, duration) = try copyAudioIntoProject(url, folder: "sounds")
    let name = name ?? url.deletingPathExtension().lastPathComponent
    let context = sourceContext(atSequence: time)
    let clip: VideoEditorSoundClip = if let context, context.clip.isPrimary {
      VideoEditorSoundClip(name: name, kind: kind, file: file, start: context.sourceTime, duration: duration)
    } else {
      VideoEditorSoundClip(
        name: name, kind: kind, file: file, start: sequenceMap.toOutput(time),
        anchor: .output, duration: duration, ducking: VideoEditorDucking(
          isEnabled: false, depth: -8, attack: 0.04, hold: 0.25, release: 0.25, followsVideoAudio: false
        )
      )
    }
    commitSoundClips(soundClips + [clip])
    selectSound(id: clip.id)
    return clip
  }

  private func copyAudioIntoProject(_ url: URL, folder: String) throws -> (file: String, duration: TimeInterval) {
    guard let project else { throw AddAudioError.noProject }
    let access = SandboxFileAccessManager.shared.beginAccessingURL(url)
    defer { access.stop() }
    guard let duration = VideoEditorSoundRenderer.fileDuration(access.url), duration > 0.001 else {
      throw AddAudioError.unreadable(url.lastPathComponent)
    }
    let directory = project.directoryURL.appendingPathComponent(folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let base = url.deletingPathExtension().lastPathComponent
    let ext = url.pathExtension
    var name = url.lastPathComponent
    var index = 2
    while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
      name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
      index += 1
    }
    try FileManager.default.copyItem(at: access.url, to: directory.appendingPathComponent(name))
    return ("\(folder)/\(name)", duration)
  }

  /// Change one sound. `coalescingKey` merges a slider drag into one undo step.
  func updateSound(
    id: String,
    coalescingKey: String? = nil,
    _ change: (inout VideoEditorSoundClip) -> Void
  ) {
    guard let index = soundClips.firstIndex(where: { $0.id == id }) else { return }
    var clips = soundClips
    change(&clips[index])
    clips[index] = Self.clamped(clips[index])
    commitSoundClips(clips, coalescingKey: coalescingKey.map { "\($0)#\(id)" })
  }

  /// Move a sound so it starts at a timeline time. A sound effect has to land
  /// on the recording (its anchor); over a space or an inserted video it stays.
  @discardableResult
  func moveSound(id: String, toSequenceStart time: TimeInterval) -> Bool {
    guard let clip = soundClips.first(where: { $0.id == id }) else { return false }
    let clamped = max(0, min(time, sequenceDuration))
    switch clip.anchor {
    case .source:
      guard let context = sourceContext(atSequence: clamped), context.clip.isPrimary else { return false }
      updateSound(id: id) { $0.start = context.sourceTime }
    case .output:
      updateSound(id: id) { $0.start = sequenceMap.toOutput(clamped) }
    }
    return true
  }

  func setSoundVolume(id: String, _ volume: Double) {
    updateSound(id: id, coalescingKey: "volume") { $0.volume = volume }
  }

  func toggleSoundMuted(id: String) {
    updateSound(id: id) { $0.isMuted.toggle() }
  }

  /// Pick "original" or a Sound Studio preset. A preset picked for the first
  /// time starts from Sound Studio's own mix; Original from a transparent one.
  func setSoundVariant(id: String, _ variant: String) {
    updateSound(id: id) { clip in
      var effect = clip.effect ?? VideoEditorSoundEffect()
      let wasOriginal = effect.isOriginal
      effect.variant = variant
      if effect.isOriginal {
        effect.mix = .neutral
      } else if wasOriginal, effect.mix == .neutral {
        effect.mix = .studioDefault
      }
      clip.effect = effect.isNeutral ? nil : effect
    }
  }

  func setSoundMix(id: String, coalescingKey: String, _ change: (inout VideoEditorSoundMix) -> Void) {
    updateSound(id: id, coalescingKey: coalescingKey) { clip in
      var effect = clip.effect ?? VideoEditorSoundEffect()
      change(&effect.mix)
      clip.effect = effect.isNeutral ? nil : effect
    }
  }

  func setSoundFades(id: String, fadeIn: TimeInterval? = nil, fadeOut: TimeInterval? = nil) {
    updateSound(id: id, coalescingKey: fadeIn != nil ? "fade-in" : "fade-out") { clip in
      if let fadeIn { clip.fadeIn = fadeIn }
      if let fadeOut { clip.fadeOut = fadeOut }
    }
  }

  /// Back to how the sound was imported (position kept).
  func resetSound(id: String) {
    let imported = project?.record.importedSounds.first { $0.id == id }
    updateSound(id: id) { clip in
      clip.volume = imported?.volume ?? 1
      clip.isMuted = false
      clip.effect = imported?.effect
      clip.fadeIn = imported?.fadeIn ?? 0
      clip.fadeOut = imported?.fadeOut ?? 0
    }
  }

  func deleteSound(id: String) {
    commitSoundClips(soundClips.filter { $0.id != id })
  }

  /// Number of other sounds of the same kind ("all clicks").
  func soundsOfSameKind(as id: String) -> Int {
    guard let clip = soundClips.first(where: { $0.id == id }) else { return 0 }
    return soundClips.filter { $0.id != id && $0.kind == clip.kind && $0.anchor == clip.anchor }.count
  }

  /// Give every sound of this kind this sound's volume, mute and preset.
  func applySoundToAllOfKind(id: String) {
    guard let source = soundClips.first(where: { $0.id == id }) else { return }
    let clips = soundClips.map { clip -> VideoEditorSoundClip in
      guard clip.kind == source.kind, clip.anchor == source.anchor else { return clip }
      var copy = clip
      copy.volume = source.volume
      copy.isMuted = source.isMuted
      copy.effect = source.effect
      return copy
    }
    commitSoundClips(clips)
  }

  private static func clamped(_ clip: VideoEditorSoundClip) -> VideoEditorSoundClip {
    VideoEditorSoundClip(
      id: clip.id, name: clip.name, kind: clip.kind, file: clip.file, start: clip.start,
      anchor: clip.anchor, duration: clip.duration, volume: clip.volume, isMuted: clip.isMuted,
      effect: clip.effect, fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, ducking: clip.ducking
    )
  }

  // MARK: - Audition

  /// Play one sound alone, as it will sound (preset, boost, volume up to 1).
  func auditionSound(id: String) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      await awaitSoundRenders(ids: [id])
      guard let clip = soundClips.first(where: { $0.id == id }), let url = soundFileURL(for: clip) else { return }
      soundAuditionPlayer?.stop()
      soundAuditionPlayer = try? AVAudioPlayer(contentsOf: url)
      soundAuditionPlayer?.volume = clip.isMuted ? 0 : Float(min(1, clip.volume))
      soundAuditionPlayer?.play()
    }
  }

  // MARK: - Renders

  /// Start (or reuse) a render for every sound whose preset or boost needs one.
  func refreshSoundRenders() {
    guard let project, !isPerformanceWorkClosed else { return }
    let liveIDs = Set(soundClips.map(\.id))
    for (id, entry) in soundRenderTasks where !liveIDs.contains(id) {
      entry.task.cancel()
      soundRenderTasks[id] = nil
      renderingSoundIDs.remove(id)
    }
    if renderedSounds.keys.contains(where: { !liveIDs.contains($0) }) {
      renderedSounds = renderedSounds.filter { liveIDs.contains($0.key) }
    }

    for clip in soundClips {
      let sourceURL = project.fileURL(for: clip)
      guard let key = VideoEditorSoundRenderer.cacheKey(for: clip, sourceURL: sourceURL) else {
        if let entry = soundRenderTasks[clip.id] {
          entry.task.cancel()
          soundRenderTasks[clip.id] = nil
          renderingSoundIDs.remove(clip.id)
        }
        continue
      }
      if renderedSounds[clip.id]?.key == key || soundRenderTasks[clip.id]?.key == key { continue }
      soundRenderTasks[clip.id]?.task.cancel()

      let id = clip.id
      let outputURL = project.renderCacheURL.appendingPathComponent("\(key).wav")
      renderingSoundIDs.insert(id)
      let task = Task { @MainActor [weak self] in
        // Sliders move in steps; render where they stop.
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled else { return }
        let result: Result<TimeInterval, Error> = await Task.detached(priority: .userInitiated) {
          Result { try VideoEditorSoundRenderer.renderIfNeeded(clip, sourceURL: sourceURL, outputURL: outputURL) }
        }.value
        guard let self, !Task.isCancelled, soundRenderTasks[id]?.key == key else { return }
        soundRenderTasks[id] = nil
        renderingSoundIDs.remove(id)
        switch result {
        case .success(let duration):
          renderedSounds[id] = VideoEditorRenderedSound(key: key, url: outputURL, duration: duration)
          rebuildPreviewForSounds()
        case .failure(let error):
          DiagnosticLogger.shared.logError(.editor, error, "Sound render failed", context: ["sound": id])
        }
      }
      soundRenderTasks[id] = (key, task)
    }
  }

  /// Wait until the given sounds (all when nil) have their current render, so
  /// an export plays exactly what the settings say.
  func awaitSoundRenders(ids: Set<String>? = nil) async {
    refreshSoundRenders()
    // Ducking under the recording's audio needs its waveform before a mix.
    if musicSounds.contains(where: { $0.ducking.isEnabled && $0.ducking.followsVideoAudio }) {
      for url in Set(placements.map { $0.clip.url ?? editingSourceURL }) {
        _ = await waveformCache.loadPeaks(for: url)
      }
    }
    let pending = soundRenderTasks.filter { ids?.contains($0.key) ?? true }.map(\.value.task)
    for task in pending {
      await task.value
    }
  }
}
