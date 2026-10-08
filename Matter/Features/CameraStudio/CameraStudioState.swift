//
//  CameraStudioState.swift
//  Matter
//
//  Camera Studio: talk to the camera reading the copy from a teleprompter
//  under it, one section at a time, and keep every take in the Video
//  Producer project. Devices, format, background, the open project and the
//  record/countdown cycle live here.
//

import AppKit
import AVFoundation
import Combine

@MainActor
final class CameraStudioState: ObservableObject {
  enum Phase: Equatable {
    case idle
    case countdown(Int)
    case recording(since: Date)
    case saving
  }

  enum BackgroundMode: String, CaseIterable, Identifiable {
    case none, blur, color, image, video
    var id: String { rawValue }
    var label: String {
      switch self {
      case .none: "Off"
      case .blur: "Blur"
      case .color: "Color"
      case .image: "Image"
      case .video: "Video"
      }
    }
  }

  /// How the person is separated from the room.
  enum Cutout: String, CaseIterable, Identifiable {
    case person, screen
    var id: String { rawValue }
    var label: String {
      switch self {
      case .person: "Person (AI)"
      case .screen: "Green Screen"
      }
    }
  }

  let capture = CameraStudioCapture()

  @Published private(set) var cameras: [RecordingCameraDevice] = []
  @Published private(set) var microphones: [RecordingMicrophoneDevice] = []
  @Published var cameraID: String { didSet { defaults.set(cameraID, forKey: Keys.camera); restartCapture() } }
  @Published var microphoneID: String { didSet { defaults.set(microphoneID, forKey: Keys.microphone); restartCapture() } }
  @Published var backgroundMode: BackgroundMode {
    didSet {
      defaults.set(backgroundMode.rawValue, forKey: Keys.background)
      // Behind a green screen there is no room to blur: blur means the AI cutout.
      if backgroundMode == .blur, cutout == .screen { cutout = .person }
      applyBackground()
    }
  }
  /// sRGB hex, "#RRGGBB".
  @Published var backgroundHex: String { didSet { defaults.set(backgroundHex, forKey: Keys.color); applyBackground() } }
  /// The last colors used, newest first.
  @Published private(set) var recentColors: [String]
  /// Gaussian sigma at 1080 px.
  @Published var blurAmount: Double { didSet { defaults.set(blurAmount, forKey: Keys.blur); applyBackground() } }
  @Published private(set) var backgroundImageURL: URL?
  @Published private(set) var backgroundVideoURL: URL?
  @Published var cutout: Cutout {
    didSet {
      defaults.set(cutout.rawValue, forKey: Keys.cutout)
      if cutout == .screen, backgroundMode == .blur { backgroundMode = .color }
      applyChromaKey()
    }
  }
  @Published var chromaKey: CameraStudioChromaKey { didSet { saveChromaKey(); applyChromaKey() } }
  /// The next click on the preview picks the screen color.
  @Published var isPickingKeyColor = false
  @Published var mirrorPreview: Bool { didSet { defaults.set(mirrorPreview, forKey: Keys.mirror) } }

  @Published var prompterSpeed: Double { didSet { defaults.set(prompterSpeed, forKey: Keys.speed) } }
  @Published var prompterFontSize: Double { didSet { defaults.set(prompterFontSize, forKey: Keys.fontSize) } }
  /// How many lines the teleprompter shows: its height follows.
  @Published var prompterLines: Double { didSet { defaults.set(prompterLines, forKey: Keys.lines) } }
  @Published var isPrompterVisible: Bool { didSet { defaults.set(isPrompterVisible, forKey: Keys.prompterVisible) } }

  /// The teleprompter's height for a number of lines at a text size: the
  /// header, the lines (font plus its 0.35 line spacing), the bottom fade.
  static func prompterHeight(lines: Double, fontSize: Double) -> CGFloat {
    CGFloat(36 + lines * fontSize * 1.55 + 28)
  }

  static func prompterLines(height: CGFloat, fontSize: Double) -> Double {
    max(1, (Double(height) - 64) / (fontSize * 1.55))
  }
  @Published var prompterOffset: CGFloat = 0
  @Published var prompterPaused = false

  @Published private(set) var phase: Phase = .idle
  @Published private(set) var level: Float = 0
  /// The last levels, oldest first, for the mic waveform.
  @Published private(set) var levelHistory: [Float] = Array(repeating: 0, count: 12)
  @Published private(set) var isClipping = false
  /// Frames per second arriving from the camera; 0 means no picture.
  @Published private(set) var cameraFPS = 0
  @Published private(set) var errorMessage: String?
  @Published private(set) var hasVideoProducer = VideoProducerLocation.url != nil
  @Published private(set) var projects: [URL] = []
  @Published private(set) var document: CameraStudioDocument?
  @Published var currentSectionID: String?

  private(set) var store: CameraStudioProjectStore?
  private let defaults = UserDefaults.standard
  private var saveWork: DispatchWorkItem?
  private var countdownTimer: Timer?
  private var scrollTimer: Timer?
  private var deviceObservers: [NSObjectProtocol] = []

  private enum Keys {
    static let camera = "cameraStudio.camera"
    static let microphone = "cameraStudio.microphone"
    static let background = "cameraStudio.background"
    static let mirror = "cameraStudio.mirror"
    static let speed = "cameraStudio.prompterSpeed"
    static let fontSize = "cameraStudio.prompterFontSize"
    static let project = "cameraStudio.lastProject"
    static let cutout = "cameraStudio.cutout"
    static let chromaKey = "cameraStudio.chromaKey"
    static let color = "cameraStudio.color"
    static let recentColors = "cameraStudio.recentColors"
    static let blur = "cameraStudio.blur"
    static let lines = "cameraStudio.prompterLines"
    static let prompterVisible = "cameraStudio.prompterVisible"
  }

  init() {
    cameraID = defaults.string(forKey: Keys.camera) ?? RecordingCameraDevice.systemDefaultID
    microphoneID = defaults.string(forKey: Keys.microphone) ?? RecordingMicrophoneDevice.systemDefaultID
    backgroundMode = BackgroundMode(rawValue: defaults.string(forKey: Keys.background) ?? "") ?? .none
    mirrorPreview = defaults.object(forKey: Keys.mirror) as? Bool ?? true
    cutout = Cutout(rawValue: defaults.string(forKey: Keys.cutout) ?? "") ?? .person
    chromaKey = Self.loadChromaKey(defaults)
    prompterSpeed = defaults.object(forKey: Keys.speed) as? Double ?? 40
    prompterFontSize = defaults.object(forKey: Keys.fontSize) as? Double ?? 30
    prompterLines = defaults.object(forKey: Keys.lines) as? Double ?? 4
    isPrompterVisible = defaults.object(forKey: Keys.prompterVisible) as? Bool ?? true
    backgroundHex = defaults.string(forKey: Keys.color) ?? "#0F0F12"
    recentColors = defaults.stringArray(forKey: Keys.recentColors) ?? []
    blurAmount = defaults.object(forKey: Keys.blur) as? Double ?? 28
    if FileManager.default.fileExists(atPath: Self.backgroundImageFile.path) { backgroundImageURL = Self.backgroundImageFile }
    backgroundVideoURL = Self.existingBackgroundVideo()

    capture.onLevel = { [weak self] value, clipping in
      Task { @MainActor in self?.receiveLevel(value, clipping: clipping) }
    }
    capture.onFrameRate = { [weak self] fps in Task { @MainActor in self?.cameraFPS = fps } }
    capture.onError = { [weak self] message in Task { @MainActor in self?.errorMessage = message } }

    for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
      deviceObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshDevices() }
      })
    }
  }

  // MARK: - Lifecycle

  func activate() async {
    refreshDevices()
    refreshProjects()
    let cameraOK = await RecordingCameraDeviceProvider.requestAccessIfNeeded()
    let micOK = await AVCaptureDevice.requestAccess(for: .audio)
    if !cameraOK || !micOK {
      errorMessage = "Matter needs Camera and Microphone access: System Settings → Privacy & Security."
    }
    applyBackground()
    applyChromaKey()
    restartCapture()
    if document == nil, let last = defaults.string(forKey: Keys.project),
       let url = projects.first(where: { $0.lastPathComponent == last }) {
      openProject(url)
    }
  }

  func deactivate() {
    if isBusy { cancelRecording() }
    capture.stop()
    store?.stopWatching()
    saveNow()
  }

  var isBusy: Bool { phase != .idle }

  private var clipUntil = Date.distantPast

  private func receiveLevel(_ value: Float, clipping: Bool) {
    level = value
    // The menu panel's mic row while a take records (level is −55…−5 dBFS).
    if case .recording = phase {
      AudioRecordingActivity.shared.reportMicrophone(decibels: value * 50 - 55)
    }
    levelHistory.removeFirst()
    levelHistory.append(value)
    if clipping { clipUntil = Date().addingTimeInterval(1.5) }
    isClipping = Date() < clipUntil
  }

  /// What the mic is hearing, for the dot next to it.
  enum MicStatus { case silent, voice, clipping }

  var micStatus: MicStatus {
    if isClipping { return .clipping }
    return (levelHistory.suffix(6).max() ?? 0) > 0.35 ? .voice : .silent
  }

  func refreshDevices() {
    cameras = RecordingCameraDeviceProvider.availableDevices(selectedDeviceID: cameraID)
    microphones = RecordingMicrophoneDeviceProvider.availableDevices(selectedDeviceID: microphoneID)
  }

  private func restartCapture() {
    errorMessage = nil
    cameraFPS = 0
    capture.setFormat(document?.format ?? .portrait)
    capture.start(
      camera: RecordingCameraDeviceProvider.captureDevice(matching: cameraID),
      microphone: RecordingMicrophoneDeviceProvider.captureDevice(matching: microphoneID)
    )
  }

  // MARK: - Background

  private static var backgroundImageFile: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/CameraStudio/background", isDirectory: false)
  }

  private static var backgroundVideoFolder: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/CameraStudio/BackgroundVideo", isDirectory: true)
  }

  private static func existingBackgroundVideo() -> URL? {
    (try? FileManager.default.contentsOfDirectory(at: backgroundVideoFolder, includingPropertiesForKeys: nil))?.first
  }

  /// A looping, silent video behind you; copied into Matter's folder like
  /// the image, keeping its extension so AVFoundation knows the type.
  func chooseBackgroundVideo() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.movie]
    panel.message = "Choose a background video — it loops, without sound"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let folder = Self.backgroundVideoFolder
    let target = folder.appendingPathComponent("background.\(url.pathExtension.isEmpty ? "mov" : url.pathExtension)")
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    do {
      try FileManager.default.copyItem(at: url, to: target)
      backgroundVideoURL = target
      backgroundMode = .video
      applyBackground()
    } catch {
      errorMessage = "Couldn't use that video: \(error.localizedDescription)"
    }
  }

  /// A color picked and kept: it goes first in the recent ones.
  func commitColor(_ hex: String) {
    guard let normalized = CameraStudioColor.normalize(hex) else { return }
    backgroundHex = normalized
    if backgroundMode != .color { backgroundMode = .color }
    recentColors = Array(([normalized] + recentColors.filter { $0 != normalized }).prefix(8))
    defaults.set(recentColors, forKey: Keys.recentColors)
  }

  /// Copies the picked image into Matter's support folder so it stays
  /// available after the sandbox permission for the original ends.
  func chooseBackgroundImage() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.message = "Choose a background image"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let target = Self.backgroundImageFile
    try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: target)
    do {
      try FileManager.default.copyItem(at: url, to: target)
      backgroundImageURL = target
      backgroundMode = .image
      applyBackground()
    } catch {
      errorMessage = "Couldn't use that image: \(error.localizedDescription)"
    }
  }

  // MARK: - Green screen

  private func applyChromaKey() {
    capture.setChromaKey(cutout == .screen ? chromaKey : nil)
  }

  /// Samples the screen color where the preview was clicked. `point` is
  /// 0…1 in the preview as shown; mirroring is undone here.
  func pickKeyColor(at point: CGPoint) {
    isPickingKeyColor = false
    let unmirrored = CGPoint(x: mirrorPreview ? 1 - point.x : point.x, y: point.y)
    capture.sampleColor(at: unmirrored) { [weak self] r, g, b in
      Task { @MainActor in
        guard let self else { return }
        var key = self.chromaKey
        key.red = r
        key.green = g
        key.blue = b
        self.chromaKey = key
        if self.cutout != .screen { self.cutout = .screen }
      }
    }
  }

  func resetChromaKey() {
    chromaKey = CameraStudioChromaKey()
  }

  private func saveChromaKey() {
    let k = chromaKey
    defaults.set([k.red, k.green, k.blue, k.tolerance, k.softness, k.spill], forKey: Keys.chromaKey)
  }

  private static func loadChromaKey(_ defaults: UserDefaults) -> CameraStudioChromaKey {
    guard let v = defaults.array(forKey: Keys.chromaKey) as? [Double], v.count == 6 else { return CameraStudioChromaKey() }
    return CameraStudioChromaKey(red: v[0], green: v[1], blue: v[2], tolerance: v[3], softness: v[4], spill: v[5])
  }

  private func applyBackground() {
    switch backgroundMode {
    case .none: capture.setBackground(.none)
    case .blur: capture.setBackground(.blur(sigma: blurAmount))
    case .color:
      let c = CameraStudioColor.rgb(backgroundHex) ?? (0.06, 0.06, 0.07)
      capture.setBackground(.color(red: c.0, green: c.1, blue: c.2))
    case .image:
      capture.setBackground(backgroundImageURL.map { .image($0) } ?? .none)
    case .video:
      capture.setBackground(backgroundVideoURL.map { .video($0) } ?? .none)
    }
  }

  // MARK: - Projects

  func chooseVideoProducer() {
    VideoProducerLocation.choose()
    hasVideoProducer = VideoProducerLocation.url != nil
    refreshProjects()
  }

  func refreshProjects() {
    projects = CameraStudioProjectStore.listProjects()
  }

  func openProject(_ folder: URL) {
    saveNow()
    store?.stopWatching()
    let store = CameraStudioProjectStore(folder: folder)
    self.store = store
    let document = store.load()
    self.document = document
    currentSectionID = document.sections.first?.id
    defaults.set(store.id, forKey: Keys.project)
    if !FileManager.default.fileExists(atPath: store.documentURL.path) { try? store.save(document) }
    store.watch { [weak self] incoming in self?.receiveExternal(incoming) }
    capture.setFormat(document.format)
    resetPrompter()
  }

  func newProject(title: String, format: CameraStudioFormat) {
    do {
      let store = try CameraStudioProjectStore.create(title: title, format: format)
      refreshProjects()
      openProject(store.folder)
    } catch {
      errorMessage = "Couldn't create the project: \(error.localizedDescription)"
    }
  }

  private func receiveExternal(_ incoming: CameraStudioDocument) {
    // Takes are Matter's: never let an older copy of the file drop a take
    // that was just recorded.
    guard var current = document, incoming != current else { return }
    var merged = incoming
    for section in current.sections {
      guard let index = merged.sections.firstIndex(where: { $0.id == section.id }) else { continue }
      let known = Set(merged.sections[index].takes.map(\.id))
      merged.sections[index].takes += section.takes.filter { !known.contains($0.id) }
    }
    current = merged
    document = current
    if !current.sections.contains(where: { $0.id == currentSectionID }) {
      currentSectionID = current.sections.first?.id
    }
  }

  /// Format can only change while the project has no takes: every take of
  /// a project shares one frame size.
  var canChangeFormat: Bool { document?.sections.allSatisfy { $0.takes.isEmpty } ?? true }

  func setFormat(_ format: CameraStudioFormat) {
    guard canChangeFormat, var document, let store else { return }
    document.format = format
    self.document = document
    capture.setFormat(format)
    let projectURL = store.folder.appendingPathComponent("project.json")
    if let data = try? Data(contentsOf: projectURL),
       var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      json["width"] = Int(format.size.width)
      json["height"] = Int(format.size.height)
      if let out = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        try? out.write(to: projectURL, options: .atomic)
      }
    }
    saveNow()
  }

  // MARK: - Sections

  var currentSection: CameraStudioSection? {
    document?.sections.first { $0.id == currentSectionID }
  }

  func selectSection(_ id: String) {
    guard !isBusy else { return }
    currentSectionID = id
    resetPrompter()
  }

  func updateSection(_ id: String, title: String? = nil, text: String? = nil) {
    guard var document, let index = document.sections.firstIndex(where: { $0.id == id }) else { return }
    if let title { document.sections[index].title = title }
    if let text { document.sections[index].text = text }
    self.document = document
    scheduleSave()
  }

  func addSection() {
    guard var document else { return }
    let id = CameraStudioDocument.nextID(prefix: "s", existing: document.sections.map(\.id))
    document.sections.append(CameraStudioSection(id: id, title: "Section \(document.sections.count + 1)", text: ""))
    self.document = document
    currentSectionID = id
    saveNow()
  }

  func deleteSection(_ id: String) {
    guard var document, document.sections.count > 1,
          let index = document.sections.firstIndex(where: { $0.id == id }) else { return }
    for take in document.sections[index].takes { trash(take) }
    document.sections.remove(at: index)
    self.document = document
    if currentSectionID == id { currentSectionID = document.sections[max(0, index - 1)].id }
    saveNow()
  }

  func moveSection(_ id: String, by delta: Int) {
    guard var document, let index = document.sections.firstIndex(where: { $0.id == id }) else { return }
    let target = index + delta
    guard document.sections.indices.contains(target) else { return }
    document.sections.swapAt(index, target)
    self.document = document
    saveNow()
  }

  func goToSection(offset: Int) {
    guard let document, let index = document.sections.firstIndex(where: { $0.id == currentSectionID }) else { return }
    let target = index + offset
    if document.sections.indices.contains(target) { selectSection(document.sections[target].id) }
  }

  // MARK: - Takes

  func useTake(_ take: CameraStudioTake, in sectionID: String) {
    guard var document, let index = document.sections.firstIndex(where: { $0.id == sectionID }) else { return }
    document.sections[index].take = take.id
    self.document = document
    saveNow()
  }

  func deleteTake(_ take: CameraStudioTake, in sectionID: String) {
    guard var document, let index = document.sections.firstIndex(where: { $0.id == sectionID }) else { return }
    document.sections[index].takes.removeAll { $0.id == take.id }
    if document.sections[index].take == take.id { document.sections[index].take = nil }
    self.document = document
    trash(take)
    saveNow()
  }

  func takeURL(_ take: CameraStudioTake) -> URL? {
    store?.folder.appendingPathComponent(take.file)
  }

  func playTake(_ take: CameraStudioTake) {
    if let url = takeURL(take) { NSWorkspace.shared.open(url) }
  }

  private func trash(_ take: CameraStudioTake) {
    if let url = takeURL(take) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
  }

  // MARK: - Recording

  func toggleRecording() {
    switch phase {
    case .idle: startCountdown()
    case .countdown: cancelRecording()
    case .recording: stopRecording()
    case .saving: break
    }
  }

  private func startCountdown() {
    guard document != nil, currentSection != nil else { return }
    resetPrompter()
    phase = .countdown(3)
    countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self, case .countdown(let n) = self.phase else { timer.invalidate(); return }
        if n > 1 {
          self.phase = .countdown(n - 1)
        } else {
          timer.invalidate()
          self.beginRecording()
        }
      }
    }
  }

  private var recordingTake: (sectionID: String, take: CameraStudioTake, url: URL)?

  private func beginRecording() {
    guard let document, let section = currentSection, let store else { phase = .idle; return }
    let allTakeIDs = document.sections.flatMap { $0.takes.map(\.id) }
    let takeID = CameraStudioDocument.nextID(prefix: "t", existing: allTakeIDs)
    let url = store.newTakeURL(sectionID: section.id, takeID: takeID)
    do {
      try capture.startRecording(to: url)
    } catch {
      errorMessage = "Couldn't start recording: \(error.localizedDescription)"
      phase = .idle
      return
    }
    let take = CameraStudioTake(id: takeID, file: "footage/\(url.lastPathComponent)", duration: 0, createdAt: Date())
    recordingTake = (section.id, take, url)
    let since = Date()
    phase = .recording(since: since)
    // The menu bar shows REC while the camera and mic are recording.
    AudioRecordingActivity.shared.begin(at: since, title: L10n.MenuPanel.recordingTake) { [weak self] in
      self?.stopRecording()
    }
    startScrolling()
  }

  func stopRecording() {
    guard case .recording = phase, let pending = recordingTake else { return }
    phase = .saving
    AudioRecordingActivity.shared.end()
    stopScrolling()
    capture.stopRecording { [weak self] duration in
      Task { @MainActor in
        guard let self else { return }
        self.recordingTake = nil
        self.phase = .idle
        guard let duration, duration > 0.3 else {
          self.errorMessage = "The take was too short and wasn't kept."
          return
        }
        guard var document = self.document,
              let index = document.sections.firstIndex(where: { $0.id == pending.sectionID }) else { return }
        var take = pending.take
        take.duration = (duration * 100).rounded() / 100
        document.sections[index].takes.append(take)
        document.sections[index].take = take.id
        self.document = document
        self.saveNow()
      }
    }
  }

  func cancelRecording() {
    countdownTimer?.invalidate()
    stopScrolling()
    if case .recording = phase {
      phase = .saving
      AudioRecordingActivity.shared.end()
      capture.stopRecording(cancel: true) { [weak self] _ in
        Task { @MainActor in self?.phase = .idle; self?.recordingTake = nil }
      }
    } else {
      phase = .idle
    }
  }

  // MARK: - Teleprompter

  func resetPrompter() {
    prompterOffset = 0
    prompterPaused = false
  }

  private func startScrolling() {
    scrollTimer?.invalidate()
    scrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.prompterPaused else { return }
        self.prompterOffset += self.prompterSpeed / 60
      }
    }
  }

  private func stopScrolling() {
    scrollTimer?.invalidate()
    scrollTimer = nil
  }

  /// Seconds of reading at a natural pace (about 2.5 words a second).
  func estimatedSeconds(_ section: CameraStudioSection) -> Double {
    Double(section.wordCount) / 2.5
  }

  // MARK: - Saving

  private func scheduleSave() {
    saveWork?.cancel()
    let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
    saveWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }

  func saveNow() {
    saveWork?.cancel()
    saveWork = nil
    guard let document, let store else { return }
    do {
      try store.save(document)
    } catch {
      errorMessage = "Couldn't save sections.json: \(error.localizedDescription)"
    }
  }

  // MARK: - Video Producer

  /// Opens the project in the Video Producer editor (npm run studio must be
  /// running).
  func openInVideoProducer() {
    guard let store, let url = URL(string: "http://localhost:4321/p/\(store.id)") else { return }
    NSWorkspace.shared.open(url)
  }

  func revealProject() {
    guard let store else { return }
    NSWorkspace.shared.activateFileViewerSelecting([store.documentURL])
  }
}
