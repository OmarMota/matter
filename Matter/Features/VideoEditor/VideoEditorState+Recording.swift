//
//  VideoEditorState+Recording.swift
//  Matter
//
//  Recording on the timeline: one place for a voice-over and for foley. Arm a
//  track (the Voice, or an effect track), press R: the microphone opens, a
//  3-2-1 of silence lets the room be measured, then the video plays from the
//  playhead and the take grows on the armed track. R or Space stop and keep it,
//  Esc throws it away. The take is cleaned by the Audio Producer
//  (`VideoEditorTakeProcessor`) and lands as a clip on its frame; the raw
//  recording stays in the project (takes/raw/), so the take can be cleaned
//  again with another preset or steps.
//
//  Like Sound Studio, the audio engine lives only while a take is recorded: an
//  engine kept open stays bound to the mic, and a Bluetooth headset then stays
//  in call mode.
//

import AppKit
@preconcurrency import AVFoundation
import Foundation

struct VideoEditorRecordingSession: Equatable {
  enum Phase: Equatable {
    case countdown(Int)
    case recording
    case processing
  }

  var phase: Phase
  let track: String
  let preset: VideoEditorTakeProcessor.Preset
  /// Timeline time the take starts at (the playhead when R was pressed).
  let startSequence: TimeInterval
  /// Where the playhead is now, for the growing clip.
  var current: TimeInterval
  /// Input peak, 0…1, for the meter.
  var level: Float = 0
  /// Seconds of silence before the video plays.
  let leadIn: TimeInterval
  /// Sample of the raw recording heard when the video started, nil before.
  var playIndex: Int?
}

extension VideoEditorState {
  static let recordingLeadIn: TimeInterval = 2.4
  /// Even without a countdown the mic gets this long to settle.
  static let recordingMinimumLeadIn: TimeInterval = 0.3

  var recordKind: VideoEditorTakeProcessor.Kind {
    recordTarget == VideoEditorSoundTrack.voiceID ? .voice : .foley
  }

  /// The preset the next take gets: the one picked, when it fits the armed track.
  var effectiveRecordPreset: VideoEditorTakeProcessor.Preset {
    if let recordPreset, recordPreset.kind == recordKind { return recordPreset }
    return .default(for: recordKind)
  }

  var isRecording: Bool { recordingSession != nil }

  /// The tracks a take can go onto: the Voice first, then the effect tracks.
  var recordTargets: [VideoEditorSoundTrack] {
    soundTracks.filter { !$0.isMusic }
  }

  /// R: start, or stop and keep.
  func toggleRecording() {
    if let session = recordingSession {
      if session.phase != .processing { finishRecording(keep: true) }
      return
    }
    Task { @MainActor [weak self] in await self?.startRecording() }
  }

  func startRecording() async {
    guard project != nil, !isGIF else {
      recordStatus = L10n.VideoProject.recordNeedsProject
      return
    }
    guard recordingSession == nil else { return }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
      recordStatus = L10n.VideoProject.recordNoMic
      return
    }
    if isPlaying { pause() }
    if !recordTargets.contains(where: { $0.id == recordTarget }) { recordTarget = VideoEditorSoundTrack.voiceID }
    recordStatus = nil
    inspectedSoundId = nil
    clearSoundSelection()

    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0,
          let mono = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: VideoEditorTakeProcessor.rate, channels: 1, interleaved: false
          ),
          let converter = AVAudioConverter(from: format, to: mono)
    else {
      recordStatus = L10n.VideoProject.recordNoInput
      return
    }
    recordingSamples = []
    recordingFirstHostTime = nil
    input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, when in
      let ratio = VideoEditorTakeProcessor.rate / format.sampleRate
      let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
      guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { return }
      var fed = false
      converter.convert(to: out, error: nil) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return buffer
      }
      guard let data = out.floatChannelData?[0] else { return }
      let samples = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
      let peak = samples.map { abs($0) }.max() ?? 0
      let host = when.isHostTimeValid ? when.hostTime : nil
      Task { @MainActor in
        guard let self, self.recordingEngine != nil else { return }
        if self.recordingFirstHostTime == nil { self.recordingFirstHostTime = host }
        self.recordingSamples += samples
        if var session = self.recordingSession {
          session.level = max(peak, session.level * 0.8)
          self.recordingSession = session
        }
      }
    }
    do {
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      recordStatus = L10n.VideoProject.recordNoInput
      return
    }
    recordingEngine = engine

    let leadIn = recordUsesCountdown ? Self.recordingLeadIn : Self.recordingMinimumLeadIn
    let start = CMTimeGetSeconds(currentTime)
    recordingSession = VideoEditorRecordingSession(
      phase: recordUsesCountdown ? .countdown(3) : .countdown(0),
      track: recordTarget,
      preset: effectiveRecordPreset,
      startSequence: start,
      current: start,
      leadIn: leadIn
    )
    // 3-2-1 over the lead-in, then the video plays.
    if recordUsesCountdown {
      for (index, n) in [2, 1].enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + leadIn / 3 * Double(index + 1)) { [weak self] in
          guard let self, var session = self.recordingSession, case .countdown = session.phase else { return }
          session.phase = .countdown(n)
          self.recordingSession = session
        }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + leadIn) { [weak self] in
      self?.beginRecordedPlayback()
    }
  }

  /// The countdown is over: the video plays and the take begins.
  private func beginRecordedPlayback() {
    guard var session = recordingSession, case .countdown = session.phase else { return }
    session.phase = .recording
    session.playIndex = recordingSampleIndexNow()
    recordingSession = session
    if !recordPlaysSound { isPreviewSilenced = true }
    play()
    recordingTimer?.invalidate()
    recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.recordingTick() }
    }
  }

  /// The raw recording's sample at this instant, from the first buffer's
  /// capture time (the buffers arrive in chunks; their clock does not).
  private func recordingSampleIndexNow() -> Int {
    guard let first = recordingFirstHostTime else { return recordingSamples.count }
    let elapsed = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: first)
    return max(0, Int(elapsed * VideoEditorTakeProcessor.rate))
  }

  private func recordingTick() {
    guard var session = recordingSession, session.phase == .recording else { return }
    let now = CMTimeGetSeconds(currentTime)
    session.current = now
    recordingSession = session
    // The timeline's end stops the take, like the video's.
    if now >= sequenceDuration - 0.02 || (!isPlaying && now > session.startSequence + 0.1) {
      finishRecording(keep: true)
    }
  }

  /// Stop. `keep` cleans the take and adds it; otherwise it is thrown away.
  func finishRecording(keep: Bool) {
    guard var session = recordingSession, session.phase != .processing else { return }
    recordingTimer?.invalidate()
    recordingTimer = nil
    recordingEngine?.inputNode.removeTap(onBus: 0)
    recordingEngine?.stop()
    recordingEngine = nil
    let end = CMTimeGetSeconds(currentTime)
    if isPlaying { pause() }
    isPreviewSilenced = false

    let samples = recordingSamples
    recordingSamples = []
    guard keep, session.phase == .recording, let playIndex = session.playIndex else {
      recordingSession = nil
      recordStatus = keep ? L10n.VideoProject.recordTooShort : L10n.VideoProject.recordCancelled
      return
    }
    let duration = min(end - session.startSequence, Double(samples.count - playIndex) / VideoEditorTakeProcessor.rate)
    guard duration >= 0.3 else {
      recordingSession = nil
      recordStatus = L10n.VideoProject.recordTooShort
      return
    }
    session.phase = .processing
    session.current = session.startSequence + duration
    recordingSession = session
    Task { @MainActor [weak self] in
      await self?.keepTake(samples, playIndex: playIndex, duration: duration, session: session)
    }
  }

  private func keepTake(_ samples: [Float], playIndex: Int, duration: TimeInterval, session: VideoEditorRecordingSession) async {
    defer { recordingSession = nil }
    do {
      let clip = try await addRecordedTake(
        samples, playIndex: playIndex, duration: duration, at: session.startSequence,
        track: session.track, preset: session.preset,
        noise: session.leadIn >= 1 ? 0.25 ... session.leadIn - 0.35 : nil
      )
      selectSound(id: clip.id)
      producerSoundId = clip.id
      recordStatus = nil
    } catch {
      recordStatus = error.localizedDescription
    }
  }

  /// Clean a recorded take and add it as a clip starting at `time` on `track`.
  /// `samples` is the whole raw recording (lead-in included), mono 48 kHz;
  /// the clip plays it from `playIndex` for `duration`. One undo step.
  @discardableResult
  func addRecordedTake(
    _ samples: [Float],
    playIndex: Int,
    duration: TimeInterval,
    at time: TimeInterval,
    track: String,
    preset: VideoEditorTakeProcessor.Preset,
    noise: ClosedRange<TimeInterval>?
  ) async throws -> VideoEditorSoundClip {
    guard let project else { throw AddAudioError.noProject }
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    let takes = project.directoryURL.appendingPathComponent("takes", isDirectory: true)
    try FileManager.default.createDirectory(at: takes.appendingPathComponent("raw", isDirectory: true), withIntermediateDirectories: true)
    let raw = "takes/raw/\(id).wav"
    try SoundDSP.wavData(samples).write(to: project.directoryURL.appendingPathComponent(raw))

    let result = await Task.detached(priority: .userInitiated) {
      VideoEditorTakeProcessor.process(samples, preset: preset, noise: noise)
    }.value
    let file = "takes/\(id).wav"
    let cleaned = Self.slice(result.samples, from: playIndex, duration: duration)
    try SoundDSP.wavData(cleaned).write(to: project.directoryURL.appendingPathComponent(file))

    let kind = preset.kind
    let number = soundClips.filter { $0.take?.kind == kind }.count + 1
    let info = VideoEditorTakeInfo(
      raw: raw, rawOffset: Double(playIndex) / VideoEditorTakeProcessor.rate, kind: kind, preset: preset,
      noiseStart: noise?.lowerBound, noiseEnd: noise?.upperBound,
      inputLoudness: result.inputLoudness, room: result.room
    )
    let base = VideoEditorSoundClip(
      name: L10n.VideoProject.takeName(kind == .voice ? L10n.VideoProject.trackVoice : "Foley", number),
      kind: kind == .voice ? "voice" : "foley",
      file: file,
      start: 0,
      duration: Double(cleaned.count) / VideoEditorTakeProcessor.rate,
      track: track,
      take: info
    )
    // On the recording it follows its frame; over a space it keeps its time.
    var clip = relocatedSound(base, toSequenceStart: time) ?? {
      var copy = base
      copy.anchor = .output
      copy.ducking = VideoEditorDucking(isEnabled: false, depth: -8, attack: 0.04, hold: 0.25, release: 0.25, followsVideoAudio: false)
      copy.start = sequenceMap.toOutput(time)
      return copy
    }()
    clip.track = track
    commitSoundClips(soundClips + [clip])
    return clip
  }

  // MARK: - Audio Producer

  /// Clean a recorded take again from its raw recording, with `preset` and
  /// every step but `disabled`. The new file replaces the clip's (one undo step).
  func reprocessTake(id: String, preset: VideoEditorTakeProcessor.Preset, disabled: Set<VideoEditorTakeProcessor.Step>) async throws {
    guard let project, let clip = soundClips.first(where: { $0.id == id }), let take = clip.take else { return }
    processingTakeIDs.insert(id)
    defer { processingTakeIDs.remove(id) }
    let rawURL = project.directoryURL.appendingPathComponent(take.raw)
    let samples = try Self.readMono(rawURL)
    let noise = take.noise
    let result = await Task.detached(priority: .userInitiated) {
      VideoEditorTakeProcessor.process(samples, preset: preset, disabled: disabled, noise: noise)
    }.value
    let cleaned = Self.slice(result.samples, from: Int(take.rawOffset * VideoEditorTakeProcessor.rate), duration: clip.duration)
    let stem = (take.raw as NSString).lastPathComponent.replacingOccurrences(of: ".wav", with: "")
    let file = "takes/\(stem)-\(Int(Date().timeIntervalSince1970 * 1000) % 100_000_000).wav"
    try SoundDSP.wavData(cleaned).write(to: project.directoryURL.appendingPathComponent(file))
    updateSound(id: id) { clip in
      clip.file = file
      clip.duration = Double(cleaned.count) / VideoEditorTakeProcessor.rate
      clip.take?.preset = preset
      clip.take?.disabled = VideoEditorTakeProcessor.Step.allCases.filter { disabled.contains($0) }
    }
  }

  /// The take shown in the Audio Producer: the one asked for, else the
  /// selected sound when it is a recorded take.
  var producerTake: VideoEditorSoundClip? {
    if let id = producerSoundId, let clip = soundClips.first(where: { $0.id == id }), clip.take != nil { return clip }
    if let selected = selectedSound, selected.take != nil { return selected }
    return nil
  }

  func openAudioProducer(for id: String) {
    producerSoundId = id
    selectSound(id: id)
    isRecordPanelOpen = true
  }

  // MARK: - Files

  static func slice(_ samples: [Float], from start: Int, duration: TimeInterval) -> [Float] {
    let a = max(0, min(samples.count, start))
    let b = max(a, min(samples.count, a + Int(duration * VideoEditorTakeProcessor.rate)))
    return Array(samples[a ..< b])
  }

  static func readMono(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
      return []
    }
    try file.read(into: buffer)
    guard let data = buffer.floatChannelData else { return [] }
    return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
  }
}
