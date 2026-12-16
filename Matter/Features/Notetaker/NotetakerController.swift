//
//  NotetakerController.swift
//  Matter
//
//  Meeting notes, on device. When a call starts the pill offers to take
//  notes; once started Matter records two tracks — your microphone ("Me")
//  and what the Mac plays ("Others"). While the call runs, every few minutes
//  at a pause, the new stretch of both tracks is transcribed with Whisper,
//  interleaved by time and titled; on stop only the last stretch is left,
//  then the local text model writes the notes. Nothing joins the call and
//  nothing leaves the Mac.
//

import AppKit
import AVFoundation

@MainActor
final class NotetakerController {
  static let shared = NotetakerController()

  let store = MeetingStore()
  private let detector = MeetingDetector()
  private var mic: DictationAudioRecorder?
  private var system: SystemAudioCapturer?
  private var micWriter: StreamingWAVWriter?
  private var systemWriter: StreamingWAVWriter?
  private var suggestedApp: String?
  private var dismissedUntilQuiet = false
  private var processing: Set<String> = []
  private var liveParts: Task<Void, Never>?

  /// A part ends at the first pause after 3 minutes; with no pause by 5 it
  /// is cut at the quietest moment.
  static let partMinimum: Double = 180
  static let partMaximum: Double = 300

  private(set) var activeMeetingID: String?
  var isRecording: Bool { activeMeetingID != nil }

  private static let suggestKey = "notetaker.suggest"

  /// Offer to take notes when a call starts.
  var suggestsAutomatically: Bool {
    get { UserDefaults.standard.object(forKey: Self.suggestKey) as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: Self.suggestKey)
      syncDetector()
    }
  }

  private var hud: DictationHUDController { DictationController.shared.hud }

  private init() {
    detector.isOwnMicrophoneBusy = { [weak self] in
      (self?.isRecording ?? false) || DictationController.shared.isRecording
    }
    detector.onChange = { [weak self] signal in self?.meetingSignal(signal) }
    let model = hud.model
    model.onAcceptMeeting = { [weak self] in self?.start(app: self?.suggestedApp) }
    model.onDismissMeeting = { [weak self] in
      self?.dismissedUntilQuiet = true
      self?.hud.restingPhase = .idle
    }
    model.onStopMeeting = { [weak self] in self?.stop() }
  }

  func startMonitoring() {
    syncDetector()
  }

  private func syncDetector() {
    if suggestsAutomatically { detector.start() } else { detector.stop() }
  }

  private func meetingSignal(_ signal: MeetingDetector.Signal?) {
    guard let signal else {
      // The call is over: drop a pending suggestion, allow the next one.
      dismissedUntilQuiet = false
      suggestedApp = nil
      if case .meetingSuggestion = hud.restingPhase { hud.restingPhase = .idle }
      return
    }
    guard !isRecording, !dismissedUntilQuiet else { return }
    suggestedApp = signal.app
    hud.restingPhase = .meetingSuggestion(signal.app)
  }

  // MARK: - Recording

  /// What a dictation already heard when it ran long and became a meeting.
  struct Carryover {
    let samples: [Float]
    let startedAt: Date
  }

  /// `carrying`: a dictation that ran long goes on as these notes. Its audio
  /// opens the Me track, no start sound plays, and only the microphone is
  /// recorded: one person thinking aloud, not a call.
  func start(app: String? = nil, carrying carryover: Carryover? = nil) {
    guard !isRecording else { return }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      hud.show(.message("Allow the microphone, then start again"), autoHideAfter: 2.5)
      return
    }
    let id = UUID().uuidString
    let startedAt = carryover?.startedAt ?? Date()
    do {
      micWriter = try StreamingWAVWriter(url: MeetingStore.micURL(id))
      systemWriter = try StreamingWAVWriter(url: MeetingStore.systemURL(id))
    } catch {
      hud.show(.message("Couldn't start notes"), autoHideAfter: 2.5)
      return
    }

    // The start sound plays first and the mic writes nothing until it has
    // finished, so the notes never open with Matter's own chime.
    let quietUntil = carryover == nil ? Date().addingTimeInterval(SoundManager.playTimed(.notesStart) + 0.15) : Date()
    let recorder = DictationAudioRecorder()
    recorder.keepsSamples = false
    let micWriter = self.micWriter
    // The moment between the dictation's microphone closing and this one
    // opening becomes silence, so the track keeps real time.
    let gap = CarryoverGap()
    if let carryover {
      micWriter?.append(carryover.samples, startedAt: carryover.startedAt)
      gap.endedAt = Date()
    }
    // The level is RMS × 8 (see DictationAudioRecorder): back to dBFS for
    // the menu panel's mic row.
    recorder.onLevel = { level in
      AudioRecordingActivity.shared.reportMicrophone(decibels: 20 * log10(max(level / 8, 1e-5)))
    }
    recorder.onSamples = { samples in
      guard Date() >= quietUntil else { return }
      if let endedAt = gap.take() {
        let chunk = Double(samples.count) / DictationAudioRecorder.sampleRate
        micWriter?.appendSilence(seconds: Date().timeIntervalSince(endedAt) - chunk)
      }
      micWriter?.append(samples)
    }
    do {
      try recorder.start()
    } catch {
      hud.show(.message(error.localizedDescription), autoHideAfter: 2.5)
      return
    }
    mic = recorder

    if carryover == nil {
      let capturer = SystemAudioCapturer()
      let systemWriter = self.systemWriter
      system = capturer
      Task {
        do {
          try await capturer.start { systemWriter?.append($0) }
        } catch {
          // Notes still work from the microphone alone.
          DiagnosticLogger.shared.logError(.recording, error, "Notetaker couldn't capture system audio")
        }
      }
    }

    activeMeetingID = id
    let title = carryover != nil ? "Long dictation" : app.map { "Meeting in \($0)" } ?? "Meeting"
    store.upsert(Meeting(
      id: id, title: title, app: app, startedAt: startedAt,
      endedAt: nil, status: .recording, error: nil, language: nil, segments: [], notes: nil, parts: []
    ))
    liveParts = Task { [weak self] in
      while (try? await Task.sleep(for: .seconds(15))) != nil {
        guard let self else { return }
        // Its own task: the stop cancels the loop, not a part half-written.
        await Task { await self.transcribeLivePart(id) }.value
      }
    }
    hud.model.meetingStartedAt = startedAt
    hud.restingPhase = .meeting
    AudioRecordingActivity.shared.begin(at: startedAt, title: L10n.MenuPanel.recordingNotes, showsInMenuBar: false) { [weak self] in
      self?.stop()
    }
    if DictationRefiner.isAvailable { DictationRefiner.prewarm() }
  }

  func stop() {
    guard let id = activeMeetingID else { return }
    activeMeetingID = nil
    AudioRecordingActivity.shared.end()
    let endedAt = Date()
    _ = mic?.stop()
    mic = nil
    let capturer = system
    system = nil
    let micWriter = self.micWriter, systemWriter = self.systemWriter
    self.micWriter = nil
    self.systemWriter = nil
    let live = liveParts
    liveParts = nil
    live?.cancel()
    dismissedUntilQuiet = true // don't offer again for the call just noted
    hud.restingPhase = .idle
    hud.show(.message("Writing your meeting notes…"), autoHideAfter: 2.5)

    Task {
      await capturer?.stop()
      micWriter?.close()
      systemWriter?.close()
      let offsets = Self.offsets(mic: micWriter?.firstSampleAt, system: systemWriter?.firstSampleAt)
      store.update(id) {
        $0.endedAt = endedAt
        $0.status = .transcribing
        $0.micOffset = offsets.mic
        $0.systemOffset = offsets.system
      }
      await live?.value // a part being written finishes first
      await process(id)
    }
  }

  // MARK: - Parts

  /// The next part while the call runs, once there is a pause to end it.
  private func transcribeLivePart(_ id: String) async {
    guard activeMeetingID == id, let meeting = store.meeting(id),
          DictationController.shared.modelState == .ready,
          let micStart = micWriter?.firstSampleAt, let micWriter
    else { return }
    // Each track starts at its own first sample; the later one is shifted
    // so the two interleave correctly.
    let offsets = Self.offsets(mic: micStart, system: systemWriter?.firstSampleAt)
    var available = offsets.mic + micWriter.duration
    if let systemWriter, systemWriter.firstSampleAt != nil {
      available = min(available, offsets.system + systemWriter.duration)
    }
    let from = meeting.transcribedUntil
    guard available - from > Self.partMinimum,
          let to = cut(id, from: from, available: available, offsets: offsets, final: false)
    else { return }
    await transcribePart(id, from: from, to: to, offsets: offsets)
  }

  /// Where the part starting at `from` ends; nil while the pause is still to come.
  private func cut(_ id: String, from: Double, available: Double, offsets: (mic: Double, system: Double), final: Bool) -> Double? {
    if final, available - from <= Self.partMaximum { return available }
    let start = from + Self.partMinimum
    let end = min(from + Self.partMaximum, available)
    guard end > start else { return nil }
    var levels: [Float] = []
    for (url, offset) in [(MeetingStore.micURL(id), offsets.mic), (MeetingStore.systemURL(id), offsets.system)] {
      let track = Self.levels(StreamingWAVWriter.samples(url, from: start - offset, to: end - offset))
      // A track that started late is silent before its first sample.
      let lead = max(0, Int(((offset - start) * 10).rounded()))
      let aligned = [Float](repeating: 0, count: min(lead, Int((end - start) * 10))) + track
      if levels.isEmpty { levels = aligned } else {
        levels = (0..<max(levels.count, aligned.count)).map {
          max($0 < levels.count ? levels[$0] : 0, $0 < aligned.count ? aligned[$0] : 0)
        }
      }
    }
    return Self.cutPoint(levels: levels, start: start, mustCut: final || available - from >= Self.partMaximum)
  }

  /// RMS of every tenth of a second.
  private static func levels(_ samples: [Float]) -> [Float] {
    stride(from: 0, to: samples.count, by: 1_600).map { i in
      let window = samples[i..<min(i + 1_600, samples.count)]
      return (window.reduce(0) { $0 + $1 * $1 } / Float(window.count)).squareRoot()
    }
  }

  /// `levels`: loudness per tenth of a second from `start`, both tracks
  /// together. The middle of the first pause — 0.6 s of quiet — or, when
  /// the part can't wait (`mustCut`), of the quietest 0.6 s.
  static func cutPoint(levels: [Float], start: Double, mustCut: Bool) -> Double? {
    let run = 6
    guard levels.count >= run else { return mustCut ? start + Double(levels.count) / 10 : nil }
    // Quiet is relative — a room hum sits well above digital silence — but
    // never as loud as a voice (0.04 and up).
    let floor = levels.sorted()[levels.count / 20]
    let quiet = min(0.025, max(0.01, floor * 1.5))
    var quietest = (index: 0, level: Float.infinity)
    for i in 0...(levels.count - run) {
      let loudest = levels[i..<(i + run)].max()!
      if loudest < quiet { return start + Double(i + run / 2) / 10 }
      if loudest < quietest.level { quietest = (i, loudest) }
    }
    return mustCut ? start + Double(quietest.index + run / 2) / 10 : nil
  }

  /// Transcribes both tracks between two times of the call, adds the turns
  /// to the meeting as one part and asks the text model for its title.
  private func transcribePart(_ id: String, from: Double, to: Double, offsets: (mic: Double, system: Double)) async {
    let dictation = DictationController.shared
    let transcriber = dictation.transcriberForNotes
    let languages = dictation.languages
    var words: [String: Int] = [:]
    var found: [Meeting.Segment] = []
    for (url, speaker, offset) in [(MeetingStore.micURL(id), "me", offsets.mic), (MeetingStore.systemURL(id), "others", offsets.system)] {
      let start = max(0, from - offset)
      let samples = StreamingWAVWriter.samples(url, from: start, to: to - offset)
      guard samples.count > 16_000 else { continue }
      do {
        let timed = try await transcriber.transcribeMeeting(samples, languages: languages)
        found += timed.map {
          Meeting.Segment(speaker: speaker, start: $0.start + start + offset, end: $0.end + start + offset, text: $0.text)
        }
        for t in timed { words[t.language, default: 0] += t.text.split(whereSeparator: \.isWhitespace).count }
      } catch {
        DiagnosticLogger.shared.logError(.recording, error, "Notetaker transcription failed")
      }
    }
    let turns = Self.turns(found)
    let language = words.max { $0.value < $1.value }?.key
    store.update(id) {
      $0.segments += turns
      $0.parts = ($0.parts ?? []) + [Meeting.Part(start: from, end: to, title: nil, language: language)]
    }
    guard !turns.isEmpty, DictationRefiner.isAvailable,
          let title = await MeetingSummarizer.partTitle(turns, language: language ?? languages[0])
    else { return }
    store.update(id) {
      guard let i = $0.parts?.lastIndex(where: { $0.start == from }) else { return }
      $0.parts?[i].title = title
    }
  }

  /// Seconds each track started after the earliest one.
  private static func offsets(mic: Date?, system: Date?) -> (mic: Double, system: Double) {
    guard let mic, let system else { return (0, 0) }
    let origin = min(mic, system)
    return (mic.timeIntervalSince(origin), system.timeIntervalSince(origin))
  }

  /// Transcribe what is left of both tracks in parts, then write the
  /// notes. Also used to retry an interrupted or failed meeting: the parts
  /// already written stay.
  func process(_ id: String) async {
    guard !processing.contains(id), activeMeetingID != id else { return }
    processing.insert(id)
    defer { processing.remove(id) }

    let dictation = DictationController.shared
    guard dictation.modelState == .ready else {
      store.update(id) { $0.status = .failed; $0.error = "The speech model isn't ready — set up dictation first." }
      return
    }
    store.update(id) {
      $0.status = .transcribing
      $0.error = nil
      // Transcribed whole before parts existed: start over.
      if $0.parts == nil { $0.segments = []; $0.parts = [] }
    }
    guard let meeting = store.meeting(id) else { return }
    let offsets = (mic: meeting.micOffset ?? 0, system: meeting.systemOffset ?? 0)
    let total = max(offsets.mic + Self.fileDuration(MeetingStore.micURL(id)),
                    offsets.system + Self.fileDuration(MeetingStore.systemURL(id)))
    var from = meeting.transcribedUntil
    while total - from > 0.5 {
      let to = cut(id, from: from, available: total, offsets: offsets, final: true) ?? total
      await transcribePart(id, from: from, to: to, offsets: offsets)
      from = to
    }

    guard let done = store.meeting(id), !done.segments.isEmpty else {
      store.update(id) { $0.status = .failed; $0.error = "No speech was heard in this recording." }
      return
    }
    // The notes are written in the language most of the call was in.
    var words: [String: Int] = [:]
    for part in done.parts ?? [] {
      guard let language = part.language else { continue }
      words[language, default: 0] += done.segments.filter { $0.start >= part.start && $0.start < part.end }
        .reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }
    store.update(id) {
      $0.language = words.max { $0.value < $1.value }?.key ?? dictation.languages[0]
      $0.status = .summarizing
    }
    await summarize(id)
  }

  func summarize(_ id: String) async {
    guard let meeting = store.meeting(id) else { return }
    let added = DictationController.shared.history.entries(inMeeting: id)
    guard !meeting.segments.isEmpty || !added.isEmpty else { return }
    guard DictationRefiner.isAvailable else {
      store.update(id) { $0.status = .ready; $0.error = "Install the writing model to get notes; the transcript is ready." }
      return
    }
    store.update(id) { $0.status = .summarizing; $0.error = nil }
    let dictated = added.map { (offset: $0.date.timeIntervalSince(meeting.startedAt), text: $0.text) }
    let language = meeting.language ?? DictationController.shared.languages[0]
    if let result = await MeetingSummarizer.summarize(meeting.segments, dictated: dictated, language: language, app: meeting.app) {
      store.update(id) {
        // A title written by hand stays when the notes are rewritten.
        if $0.titleIsCustom != true { $0.title = result.title }
        $0.notes = result.notes
        $0.prompt = result.prompt
        $0.status = .ready
      }
      hud.show(.message("Meeting notes ready"), autoHideAfter: 3)
      MatterSound.notesReady.play()
    } else {
      store.update(id) { $0.status = .ready; $0.error = "The notes couldn't be written — try again from the meeting." }
    }
  }

  /// Only the prompt with what to do next; the notes stay as they are.
  func writePrompt(_ id: String) async {
    guard let meeting = store.meeting(id), DictationRefiner.isAvailable else { return }
    let added = DictationController.shared.history.entries(inMeeting: id)
    guard !meeting.segments.isEmpty || !added.isEmpty else { return }
    store.update(id) { $0.status = .summarizing; $0.error = nil }
    let dictated = added.map { (offset: $0.date.timeIntervalSince(meeting.startedAt), text: $0.text) }
    let language = meeting.language ?? DictationController.shared.languages[0]
    let prompt = await MeetingSummarizer.prompt(for: meeting, dictated: dictated, language: language)
    store.update(id) {
      $0.status = .ready
      if let prompt { $0.prompt = prompt } else { $0.error = "The prompt couldn't be written — try again from the meeting." }
    }
  }

  /// A discussion that starts from a dictation (right-click in History):
  /// no recording, just what was dictated, and notes written from it.
  func startDiscussion(from entryID: String) -> String? {
    let history = DictationController.shared.history
    guard let entry = history.entries.first(where: { $0.id == entryID }) else { return nil }
    let id = UUID().uuidString
    let words = entry.text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
    store.upsert(Meeting(
      id: id, title: words.isEmpty ? "Discussion" : words, app: nil, startedAt: entry.date,
      endedAt: entry.date.addingTimeInterval(entry.duration), status: .ready, error: nil,
      language: nil, segments: [], notes: nil
    ))
    history.assign(id: entryID, to: id)
    return id
  }

  func delete(_ id: String) {
    store.delete(id)
    DictationController.shared.history.detachAll(fromMeeting: id)
  }

  /// Both tracks' lines as the conversation's turns, without the echo.
  static func turns(_ segments: [Meeting.Segment]) -> [Meeting.Segment] {
    merge(removingEcho(segments).sorted { $0.start < $1.start })
  }

  /// Without headphones the microphone also hears the call: a "Me" line that
  /// repeats what "Others" said at the same moment is that echo, not you.
  /// Only words that say something count: "che", "per", "questo" are in
  /// every line of a conversation on the same topic, and matching on them
  /// deleted real replies. A short line ("sì", "ok, perfetto") is kept —
  /// unless it sits in a run of lines that is mostly echo: the call reaches
  /// the microphone quietly and Whisper writes it in fragments of a few
  /// words, each too short to judge alone, often around a real sentence.
  static func removingEcho(_ segments: [Meeting.Segment]) -> [Meeting.Segment] {
    func words(_ text: String) -> [String] {
      text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        .filter { $0.count > 3 && !commonWords.contains($0) }
    }
    let others = segments.filter { $0.speaker == "others" }
    func repeated(_ mine: [String], from start: Double, to end: Double) -> Double {
      guard !mine.isEmpty else { return 0 }
      let heard = Set(others.filter { $0.end > start - 3 && $0.start < end + 3 }.flatMap { words($0.text) })
      return Double(mine.filter { heard.contains($0) }.count) / Double(mine.count)
    }

    let mine = segments.indices.filter { segments[$0].speaker == "me" }.sorted { segments[$0].start < segments[$1].start }
    // Runs of "Me" lines with under 2.5 s between them.
    var runs: [[Int]] = []
    for i in mine {
      if let last = runs.last?.last, segments[i].start - segments[last].end < 2.5 { runs[runs.count - 1].append(i) } else { runs.append([i]) }
    }
    var echo = Set<Int>()
    for run in runs {
      let runWords = run.flatMap { words(segments[$0].text) }
      let runIsEcho = runWords.count >= 3
        && repeated(runWords, from: segments[run.first!].start, to: segments[run.last!].end) >= 0.5
      for i in run {
        let own = words(segments[i].text)
        guard repeated(own, from: segments[i].start, to: segments[i].end) >= 0.7 else { continue }
        if own.count >= 3 || runIsEcho { echo.insert(i) }
      }
    }
    return segments.indices.filter { !echo.contains($0) }.map { segments[$0] }
  }

  private static let commonWords: Set<String> = [
    "anche", "ancora", "allora", "adesso", "come", "cosa", "così", "dove", "dopo", "essere", "fare", "fatto",
    "loro", "molto", "nella", "nelle", "negli", "della", "delle", "degli", "dalla", "dalle", "alla", "alle",
    "agli", "noi", "perché", "però", "poco", "poi", "proprio", "quale", "quando", "quanto", "quella", "quelle",
    "quello", "quelli", "questa", "queste", "questo", "questi", "sono", "siamo", "stato", "stata", "tutto",
    "tutti", "tutte", "una", "uno", "vero", "anzi", "cioè", "comunque", "quindi", "magari", "infatti", "ecco",
    "about", "also", "because", "been", "could", "does", "from", "have", "just", "like", "more", "much",
    "only", "really", "should", "some", "that", "them", "then", "there", "these", "they", "this", "those",
    "what", "when", "where", "which", "will", "with", "would", "your", "yeah", "okay",
  ]

  /// Consecutive lines by the same speaker read as one turn.
  static func merge(_ segments: [Meeting.Segment]) -> [Meeting.Segment] {
    var out: [Meeting.Segment] = []
    for segment in segments {
      if var last = out.last, last.speaker == segment.speaker, segment.start - last.end < 2.5, last.text.count < 600 {
        last.text += " " + segment.text
        last.end = segment.end
        out[out.count - 1] = last
      } else {
        out.append(segment)
      }
    }
    return out
  }

  /// Seconds of audio in a track (16 kHz, 16-bit).
  private static func fileDuration(_ url: URL) -> Double {
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    return Double(max(0, size - 44)) / 32_000
  }
}

/// When a carried-over dictation ended, handed once to the capture queue.
private nonisolated final class CarryoverGap: @unchecked Sendable {
  private let lock = NSLock()
  var endedAt: Date?

  func take() -> Date? {
    lock.lock()
    defer { lock.unlock() }
    let value = endedAt
    endedAt = nil
    return value
  }
}
