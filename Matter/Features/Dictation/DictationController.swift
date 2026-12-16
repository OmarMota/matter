//
//  DictationController.swift
//  Matter
//
//  Push-to-talk dictation, end to end and on device:
//  Ctrl (hold or double-tap) → microphone → Whisper → local clean-up in the
//  speaker's style → pasted into the focused text field (what you had copied
//  comes back to the clipboard; if the paste didn't land, the text stays
//  there instead) → kept in the history shown in the Wall.
//

import AppKit
import AVFoundation

@MainActor
final class DictationController {
  static let shared = DictationController()

  enum ModelState: Equatable {
    case notInstalled
    case downloading(Double)
    case loading
    case ready
    case failed(String)
  }

  private enum Keys {
    static let enabled = "dictation.enabled"
    static let refine = "dictation.refine"
    static let language = "dictation.language" // before 2.1: "auto" | one code
    static let languages = "dictation.languages"
    static let widget = "dictation.widget"
  }

  private(set) var modelState: ModelState = .notInstalled
  let history = DictationHistoryStore()
  let voiceProfile = DictationVoiceProfileStore()
  let speakingDays = DictationSpeakingDaysStore()

  private let recorder = DictationAudioRecorder()
  private let transcriber = DictationTranscriber()
  /// The loaded Whisper instance, shared with meeting notes.
  var transcriberForNotes: DictationTranscriber { transcriber }
  private let hotkeys = DictationHotkeyMonitor()
  /// Shared with the notetaker, which parks its own states in the pill.
  let hud = DictationHUDController()
  private(set) var isRecording = false
  private var isProcessing = false
  private var startedAt = Date()
  private var recordingSession: UUID?
  /// The app in front when dictation began: the paste goes there or nowhere.
  private var startedIn: pid_t?

  var isEnabled: Bool {
    get { UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: Keys.enabled)
      syncHotkeys()
    }
  }

  var refineEnabled: Bool {
    get { UserDefaults.standard.object(forKey: Keys.refine) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: Keys.refine) }
  }

  /// Keep the slim Voice handle on screen between dictations.
  var showsWidget: Bool {
    get { UserDefaults.standard.object(forKey: Keys.widget) as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: Keys.widget)
      syncWidget()
    }
  }

  /// What Whisper may hear, as ISO codes ("it", "en", …). More than one:
  /// it picks among them, each recording (or, in meetings, each half
  /// minute) on its own. One: it always writes that language.
  var languages: [String] {
    get {
      if let saved = UserDefaults.standard.stringArray(forKey: Keys.languages), !saved.isEmpty { return saved }
      // The old single choice carries over: a forced language stays forced.
      if let old = UserDefaults.standard.string(forKey: Keys.language), old != "auto" { return [old] }
      return DictationTranscriber.defaultLanguages
    }
    set {
      let known = newValue.filter { DictationTranscriber.supportedLanguages[$0] != nil }
      var unique: [String] = []
      for code in known where !unique.contains(code) { unique.append(code) }
      UserDefaults.standard.set(unique.isEmpty ? DictationTranscriber.defaultLanguages : unique, forKey: Keys.languages)
    }
  }

  private init() {
    DictationDucker.shared.restoreAfterCrash()
    hotkeys.onStart = { [weak self] in self?.begin() ?? false }
    hotkeys.onLock = { [weak self] in self?.hud.model.locked = true }
    hotkeys.onFinish = { [weak self] in self?.finish() }
    hotkeys.onCancel = { [weak self] byUser in self?.cancel(byUser: byUser) }
    hud.model.onStartHandsFree = { [weak self] in self?.beginHandsFree() }
    hud.model.onUndoCancel = { [weak self] in self?.undoCancel() }
    hud.model.onPasteTranscript = { [weak self] text in
      Task {
        if await DictationInserter.pasteNow(text) {
          self?.hud.show(.done(inserted: true), autoHideAfter: 1.2)
        } else {
          // Still nowhere to paste: the card stays, and says what to do.
          self?.hud.model.pasteRefused = true
        }
      }
    }
    hud.model.onStop = { [weak self] in
      self?.hotkeys.endLockedSession()
      self?.finish()
    }
    recorder.onLevel = { [weak self] level in self?.hud.setLevel(level) }
  }

  /// Called at launch: listens for Ctrl and warms the model if it's there.
  func start() {
    syncHotkeys()
    syncWidget()
    if DictationTranscriber.isModelDownloaded {
      Task { await loadModel() }
    }
  }

  /// Downloads (once) and loads the speech model.
  func prepare() {
    switch modelState {
    case .downloading, .loading, .ready: return
    default: break
    }
    Task {
      if !DictationTranscriber.isModelDownloaded {
        modelState = .downloading(0)
        do {
          try await transcriber.download { fraction in
            Task { @MainActor in
              if case .downloading = DictationController.shared.modelState {
                DictationController.shared.modelState = .downloading(fraction)
              }
            }
          }
        } catch {
          modelState = .failed(error.localizedDescription)
          return
        }
      }
      await loadModel()
    }
    if !AXIsProcessTrusted() { requestAccessibility() }
  }

  /// The speech package was removed in setup: let go of the model.
  func modelWasRemoved() {
    Task { await transcriber.unload() }
    modelState = .notInstalled
    syncWidget()
  }

  func requestAccessibility() {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
  }

  private func loadModel() async {
    modelState = .loading
    do {
      try await transcriber.load()
      modelState = .ready
      syncWidget()
    } catch {
      modelState = .failed(error.localizedDescription)
    }
  }

  private func syncHotkeys() {
    if isEnabled { hotkeys.start() } else { hotkeys.stop() }
    syncWidget()
  }

  private func syncWidget() {
    hud.showsWhenIdle = isEnabled && showsWidget && modelState == .ready
  }

  /// Clicking the resting widget: dictate until Ctrl is tapped or Stop clicked.
  private func beginHandsFree() {
    begin()
    guard isRecording else { return }
    hotkeys.enterLockedSession()
    hud.model.locked = true
  }

  // MARK: - Session

  @discardableResult
  private func begin() -> Bool {
    guard !isRecording else { return false }
    guard !isProcessing else {
      hud.show(.message("Still writing the last dictation…"), autoHideAfter: 1.4)
      return false
    }
    guard modelState == .ready else {
      let note: String
      switch modelState {
      case .loading: note = "Dictation is warming up…"
      case .downloading: note = "Speech model still downloading…"
      default: note = DictationError.modelNotReady.localizedDescription
      }
      hud.show(.message(note), autoHideAfter: 2)
      if modelState == .notInstalled { BaseWindowController.shared.show() }
      return false
    }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized:
      break
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      hud.show(.message("Allow the microphone, then try again"), autoHideAfter: 2.5)
      return false
    default:
      hud.show(.message(DictationError.microphoneDenied.localizedDescription), autoHideAfter: 2.5)
      return false
    }
    // The pill and the start sound wait for the microphone's first real
    // sound: shown at once, they said "speak" while the mic still handed
    // over silence, and the first words were lost.
    let session = UUID()
    listeningSession = session
    recorder.onFirstSound = { [weak self] in self?.announceListening(session) }
    do {
      try recorder.start()
    } catch {
      hud.show(.message(error.localizedDescription), autoHideAfter: 2.5)
      return false
    }
    isRecording = true
    startedAt = Date()
    let recording = UUID()
    recordingSession = recording
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.meetingAfter) { [weak self] in self?.becomeMeeting(recording) }
    startedIn = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if refineEnabled { DictationRefiner.prewarm() }
    hud.model.locked = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.announceListening(session) }
    return true
  }

  private var listeningSession: UUID?

  /// A dictation this long goes on as meeting notes: transcribed in parts
  /// while it runs instead of all at once at the end, so a long session never
  /// waits minutes to be written.
  static var meetingAfter: TimeInterval {
    let custom = UserDefaults.standard.double(forKey: "dictation.meetingAfterSeconds")
    return custom > 0 ? custom : 8 * 60
  }

  private func becomeMeeting(_ session: UUID) {
    guard isRecording, recordingSession == session, !NotetakerController.shared.isRecording else { return }
    let (samples, _) = recorder.stop()
    DictationDucker.shared.restore()
    isRecording = false
    listeningSession = nil
    hud.model.locked = false
    hotkeys.endLockedSession()
    NotetakerController.shared.start(carrying: .init(samples: samples, startedAt: startedAt))
    hud.show(.message("Past \(Int(Self.meetingAfter / 60)) minutes: it goes on as meeting notes"), autoHideAfter: 3.5)
  }

  /// Once per dictation: on the first real sound, or after a second at most.
  private func announceListening(_ session: UUID) {
    guard listeningSession == session, isRecording else { return }
    listeningSession = nil
    hud.show(.listening)
    MatterSound.dictationStart.play()
    DictationDucker.shared.duck()
  }

  /// An Esc'd dictation: its audio is already on disk; for a few seconds Undo
  /// can still paste it, then it is transcribed quietly into the history.
  private var cancelled: (id: String, samples: [Float], peak: Float, duration: TimeInterval)?
  private var cancelledExpiry: DispatchWorkItem?
  /// Keep in step with the bar in DictationHUD's cancelled pill.
  private static let undoWindow: TimeInterval = 5

  private func cancel(byUser: Bool) {
    guard isRecording else { return }
    let (samples, peak) = recorder.stop()
    DictationDucker.shared.restore()
    isRecording = false
    guard byUser else { hud.hide(); return }
    hud.model.locked = false
    MatterSound.dictationCancel.play()
    saveCancelledNow()
    let pending = (id: UUID().uuidString, samples: samples, peak: peak, duration: Date().timeIntervalSince(startedAt))
    guard Self.hasSpeech(samples: samples, peak: peak) else { hud.hide(); return }
    DispatchQueue.global(qos: .utility).async { DictationHistoryStore.writeAudio(samples, id: pending.id) }
    cancelled = pending
    let expiry = DispatchWorkItem { [weak self] in self?.saveCancelledNow() }
    cancelledExpiry = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoWindow, execute: expiry)
    hud.show(.cancelled(until: Date().addingTimeInterval(Self.undoWindow)), autoHideAfter: Self.undoWindow)
  }

  /// Undo on the cancelled pill: the dictation goes on as if Esc had never
  /// been pressed, and is pasted wherever you are now.
  private func undoCancel() {
    guard let pending = cancelled, !isRecording, !isProcessing else { return }
    cancelled = nil
    cancelledExpiry?.cancel()
    process(samples: pending.samples, peak: pending.peak, duration: pending.duration, id: pending.id)
  }

  /// Esc means "don't paste", not "throw away": the words still land in the
  /// history, where they can be copied or added to a meeting later.
  private func saveCancelledNow() {
    cancelledExpiry?.cancel()
    guard let pending = cancelled else { return }
    cancelled = nil
    let languages = self.languages
    Task {
      let heard = try? await transcriber.transcribe(pending.samples, languages: languages)
      guard let raw = heard?.text, let spokenLanguage = heard?.language, !raw.isEmpty else {
        try? FileManager.default.removeItem(at: DictationHistoryStore.audioURL(for: pending.id))
        return
      }
      var text = raw
      if refineEnabled, DictationRefiner.isAvailable,
         let polished = await DictationRefiner.refine(raw, language: spokenLanguage) {
        text = polished
      }
      history.add(DictationEntry(
        id: pending.id, date: Date().addingTimeInterval(-pending.duration), raw: raw, text: text,
        refined: text != raw, edited: false, inserted: false, appName: nil, duration: pending.duration,
        cancelled: true
      ))
    }
  }

  /// Under half a second, or never above a whisper: nothing was said.
  private static func hasSpeech(samples: [Float], peak: Float) -> Bool {
    Double(samples.count) / DictationAudioRecorder.sampleRate > 0.5 && peak > 0.01
  }

  private func finish() {
    guard isRecording else { return }
    saveCancelledNow()
    let (samples, peak) = recorder.stop()
    DictationDucker.shared.restore()
    isRecording = false
    hud.model.locked = false
    process(samples: samples, peak: peak, duration: Date().timeIntervalSince(startedAt), target: startedIn)
  }

  /// `target` nil (Undo after Esc): paste wherever you are now. `id` set:
  /// the audio is already saved under it.
  private func process(samples: [Float], peak: Float, duration: TimeInterval, target: pid_t? = nil, id savedID: String? = nil) {
    guard Self.hasSpeech(samples: samples, peak: peak) else {
      hud.show(.message(DictationError.noSpeech.localizedDescription), autoHideAfter: 1.4)
      return
    }

    let id = savedID ?? UUID().uuidString
    if savedID == nil {
      DispatchQueue.global(qos: .utility).async { DictationHistoryStore.writeAudio(samples, id: id) }
    }

    isProcessing = true
    hud.show(.transcribing)
    let languages = self.languages
    Task {
      defer { isProcessing = false }
      let raw: String
      let spokenLanguage: String
      let transcribeStart = Date()
      do {
        (raw, spokenLanguage) = try await transcriber.transcribe(samples, languages: languages)
      } catch {
        hud.show(.message("Couldn't transcribe"), autoHideAfter: 2.5)
        return
      }
      guard !raw.isEmpty else {
        hud.show(.message(DictationError.noSpeech.localizedDescription), autoHideAfter: 1.4)
        return
      }

      let transcribeSeconds = Date().timeIntervalSince(transcribeStart)
      var text = raw
      var refined = false
      var polishSeconds: Double?
      if refineEnabled, DictationRefiner.isAvailable {
        let polishStart = Date()
        defer { polishSeconds = Date().timeIntervalSince(polishStart) }
        hud.show(.refining)
        if let polished = await DictationRefiner.refine(raw, language: spokenLanguage) {
          text = polished
          refined = polished != raw
        }
      }

      let result = await DictationInserter.deliver(text, startedIn: target)
      history.add(DictationEntry(
        id: id, date: Date(), raw: raw, text: text,
        refined: refined, edited: false, inserted: result.inserted,
        appName: result.appName, duration: duration,
        transcribeSeconds: transcribeSeconds, polishSeconds: polishSeconds
      ))
      MatterSound.dictationDone.play()
      if result.inserted {
        hud.show(.done(inserted: true), autoHideAfter: 1.2)
      } else {
        // Nowhere to paste: show the text, so it can be copied from here.
        hud.show(.transcript(text), autoHideAfter: 20)
      }
      voiceProfile.refreshIfDue(history: history)
      speakingDays.refresh(history: history)
    }
  }
}
