//
//  NotetakerController.swift
//  Matter
//
//  Meeting notes, on device. When a call starts the pill offers to take
//  notes; once started Matter records two tracks — your microphone ("Me")
//  and what the Mac plays ("Others") — then, when you stop, transcribes both
//  with Whisper, interleaves them by time and writes the notes with the
//  local text model. Nothing joins the call and nothing leaves the Mac.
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

  func start(app: String? = nil) {
    guard !isRecording else { return }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      hud.show(.message("Allow the microphone, then start again"), autoHideAfter: 2.5)
      return
    }
    let id = UUID().uuidString
    let startedAt = Date()
    do {
      micWriter = try StreamingWAVWriter(url: MeetingStore.micURL(id))
      systemWriter = try StreamingWAVWriter(url: MeetingStore.systemURL(id))
    } catch {
      hud.show(.message("Couldn't start notes"), autoHideAfter: 2.5)
      return
    }

    // The start sound plays first and the mic writes nothing until it has
    // finished, so the notes never open with Matter's own chime.
    let quietUntil = Date().addingTimeInterval(SoundManager.playTimed(.notesStart) + 0.15)
    let recorder = DictationAudioRecorder()
    recorder.keepsSamples = false
    let micWriter = self.micWriter
    // The level is RMS × 8 (see DictationAudioRecorder): back to dBFS for
    // the menu panel's mic row.
    recorder.onLevel = { level in
      AudioRecordingActivity.shared.reportMicrophone(decibels: 20 * log10(max(level / 8, 1e-5)))
    }
    recorder.onSamples = { samples in
      guard Date() >= quietUntil else { return }
      micWriter?.append(samples)
    }
    do {
      try recorder.start()
    } catch {
      hud.show(.message(error.localizedDescription), autoHideAfter: 2.5)
      return
    }
    mic = recorder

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

    activeMeetingID = id
    store.upsert(Meeting(
      id: id, title: app.map { "Meeting in \($0)" } ?? "Meeting", app: app, startedAt: startedAt,
      endedAt: nil, status: .recording, error: nil, language: nil, segments: [], notes: nil
    ))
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
    dismissedUntilQuiet = true // don't offer again for the call just noted
    hud.restingPhase = .idle
    hud.show(.message("Writing your meeting notes…"), autoHideAfter: 2.5)

    Task {
      await capturer?.stop()
      micWriter?.close()
      systemWriter?.close()
      store.update(id) {
        $0.endedAt = endedAt
        $0.status = .transcribing
      }
      // Each track starts at its own first sample; shift the later one's
      // timestamps so the two interleave correctly.
      let offsets = Self.offsets(mic: micWriter?.firstSampleAt, system: systemWriter?.firstSampleAt)
      await process(id, micOffset: offsets.mic, systemOffset: offsets.system)
    }
  }

  /// Seconds each track started after the earliest one.
  private static func offsets(mic: Date?, system: Date?) -> (mic: Double, system: Double) {
    guard let mic, let system else { return (0, 0) }
    let origin = min(mic, system)
    return (mic.timeIntervalSince(origin), system.timeIntervalSince(origin))
  }

  /// Transcribe both tracks, interleave them, write the notes. Also used to
  /// retry an interrupted or failed meeting.
  func process(_ id: String, micOffset: Double = 0, systemOffset: Double = 0) async {
    guard !processing.contains(id) else { return }
    processing.insert(id)
    defer { processing.remove(id) }

    let dictation = DictationController.shared
    guard dictation.modelState == .ready else {
      store.update(id) { $0.status = .failed; $0.error = "The speech model isn't ready — set up dictation first." }
      return
    }
    store.update(id) { $0.status = .transcribing; $0.error = nil }
    let transcriber = dictation.transcriberForNotes
    let micURL = MeetingStore.micURL(id), systemURL = MeetingStore.systemURL(id)
    let languages = dictation.languages
    var words: [String: Int] = [:]

    var segments: [Meeting.Segment] = []
    for (url, speaker, offset) in [(micURL, "me", micOffset), (systemURL, "others", systemOffset)] {
      guard Self.hasAudio(url) else { continue }
      do {
        let timed = try await transcriber.transcribeFile(url, languages: languages)
        segments += timed.map { Meeting.Segment(speaker: speaker, start: $0.start + offset, end: $0.end + offset, text: $0.text) }
        for t in timed { words[t.language, default: 0] += t.text.split(whereSeparator: \.isWhitespace).count }
      } catch {
        DiagnosticLogger.shared.logError(.recording, error, "Notetaker transcription failed")
      }
    }
    // The notes are written in the language most of the call was in.
    let language = words.max { $0.value < $1.value }?.key ?? languages[0]
    segments = Self.merge(Self.removingEcho(segments).sorted { $0.start < $1.start })
    guard !segments.isEmpty else {
      store.update(id) { $0.status = .failed; $0.error = "No speech was heard in this recording." }
      return
    }
    store.update(id) {
      $0.segments = segments
      $0.language = language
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
        $0.title = result.title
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

  /// Without headphones the microphone also hears the call: a "Me" line that
  /// repeats what "Others" said at the same moment is that echo, not you.
  /// Only words that say something count: "che", "per", "questo" are in
  /// every line of a conversation on the same topic, and matching on them
  /// deleted real replies. A short line ("sì", "ok, perfetto") is kept.
  static func removingEcho(_ segments: [Meeting.Segment]) -> [Meeting.Segment] {
    func words(_ text: String) -> [String] {
      text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        .filter { $0.count > 3 && !commonWords.contains($0) }
    }
    let others = segments.filter { $0.speaker == "others" }
    return segments.filter { segment in
      guard segment.speaker == "me" else { return true }
      let mine = words(segment.text)
      guard mine.count >= 3 else { return true }
      let heard = Set(others.filter { $0.end > segment.start - 3 && $0.start < segment.end + 3 }.flatMap { words($0.text) })
      let shared = mine.filter { heard.contains($0) }.count
      return Double(shared) / Double(mine.count) < 0.7
    }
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
  private static func merge(_ segments: [Meeting.Segment]) -> [Meeting.Segment] {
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

  /// Under a second of audio, or digital silence (e.g. nothing played).
  private static func hasAudio(_ url: URL) -> Bool {
    guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 44 + 32_000 else { return false }
    var peak: Int16 = 0
    data.withUnsafeBytes { raw in
      let samples = raw.bindMemory(to: Int16.self).dropFirst(22)
      var i = samples.startIndex
      while i < samples.endIndex {
        peak = max(peak, abs(samples[i] == .min ? .max : samples[i]))
        i += 160 // every 10 ms is plenty to tell silence
      }
    }
    return peak > 300
  }
}
