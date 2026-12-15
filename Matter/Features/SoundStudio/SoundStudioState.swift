//
//  SoundStudioState.swift
//  Matter
//
//  Sound Studio: make a sound with your mouth, get clean sounds back. One
//  take at a time (up to 4 s, silence trimmed), analysed once, then each
//  variant is re-rendered with the mix whenever a slider moves. The result
//  can replace one of Matter's sounds, be saved as a WAV, or go to the
//  Video Producer sound library.
//

import AppKit
@preconcurrency import AVFoundation
import Combine

/// A sound added by Generate: its own variant, shape and mix, rendered once
/// and kept beside the presets. Rolling again adds another; it never touches
/// the presets or the other rolls.
struct RolledSound: Identifiable, Sendable {
  let id = UUID()
  let number: Int
  var variant: SoundDSP.Variant
  var analysis: SoundDSP.Analysis
  var mix: SoundDSP.Mix
  var samples: [Float] = []
  var title: String { "Roll \(number)" }
}

@MainActor
final class SoundStudioState: ObservableObject {
  /// What the mix and the output act on: one of the presets, or a roll.
  enum Selection: Equatable { case preset(SoundDSP.Variant), rolled(UUID) }

  enum Phase: Equatable { case idle, recording, processing }

  @Published private(set) var phase: Phase = .idle
  @Published private(set) var level: Float = 0
  @Published private(set) var take: [Float] = []
  @Published private(set) var analysis: SoundDSP.Analysis?
  @Published private(set) var rendered: [SoundDSP.Variant: [Float]] = [:]
  @Published private(set) var selection: Selection = .preset(.tone)
  /// The mix on the sliders: the presets' shared mix, or the selected roll's own.
  @Published var mix = SoundDSP.Mix() { didSet { if !rolling { mixChanged() } } }
  @Published private(set) var rolls: [RolledSound] = []
  private var presetMix = SoundDSP.Mix()
  private var rollCount = 0
  @Published private(set) var sets: [SoundSet] = []
  @Published var setName = ""
  @Published private(set) var isNaming = false
  private var rolling = false
  private var playWork: DispatchWorkItem?
  @Published var target: MatterSound = .capture
  @Published private(set) var message: String?
  @Published private(set) var customized: Set<MatterSound> = []
  @Published private(set) var disabled: Set<MatterSound> = []

  /// Made per take and dropped after: an engine kept alive stays bound to the
  /// mic, and a Bluetooth headset then stays in call mode (quiet, mono music).
  private var engine: AVAudioEngine?
  private var recorded: [Float] = []
  private var recordStart = Date()
  private var stopTimer: Timer?
  private var renderWork: DispatchWorkItem?
  private var player: AVAudioPlayer?
  private static let maxSeconds = 4.0

  init() {
    refreshCustomized()
    sets = SoundSets.list()
  }

  func refreshCustomized() {
    customized = Set(MatterSound.allCases.filter(\.hasCustom))
    disabled = Set(MatterSound.allCases.filter { !$0.isEnabled })
  }

  func setEnabled(_ sound: MatterSound, _ on: Bool) {
    sound.isEnabled = on
    refreshCustomized()
  }

  // MARK: - Recording

  func toggleRecording() {
    switch phase {
    case .idle: Task { await startRecording() }
    case .recording: stopRecording()
    case .processing: break
    }
  }

  private func startRecording() async {
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
      message = "Matter needs Microphone access: System Settings → Privacy & Security."
      return
    }
    message = nil
    recorded = []
    let engine = AVAudioEngine()
    let input = engine.inputNode
    Self.useMacMicrophone(input)
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0,
          let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SoundDSP.rate, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: format, to: mono) else {
      message = "No microphone input."
      return
    }
    input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
      let ratio = SoundDSP.rate / format.sampleRate
      let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
      guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { return }
      var fed = false
      converter.convert(to: out, error: nil) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true; status.pointee = .haveData; return buffer
      }
      guard let data = out.floatChannelData?[0] else { return }
      let samples = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
      let peak = samples.map { abs($0) }.max() ?? 0
      Task { @MainActor in
        guard let self, self.phase == .recording else { return }
        self.recorded += samples
        self.level = max(peak, self.level * 0.8)
      }
    }
    do {
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      message = "Couldn't open the microphone: \(error.localizedDescription)"
      return
    }
    self.engine = engine
    phase = .recording
    recordStart = Date()
    stopTimer = Timer.scheduledTimer(withTimeInterval: Self.maxSeconds, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.stopRecording() }
    }
  }

  /// Records from the Mac's own microphone, like the rest of Matter: the
  /// AirPods mic would put them in call mode and distort the music in them.
  private static func useMacMicrophone(_ input: AVAudioInputNode) {
    guard let uid = RecordingMicrophoneDeviceProvider.builtInDevice()?.uniqueID,
          let unit = input.audioUnit else { return }
    var cfUID = uid as CFString
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address,
        UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device
      )
    }
    guard status == noErr, device != kAudioObjectUnknown else { return }
    AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
      &device, UInt32(MemoryLayout<AudioDeviceID>.size)
    )
  }

  func stopRecording() {
    guard phase == .recording else { return }
    stopTimer?.invalidate()
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    engine = nil
    level = 0
    phase = .processing
    let raw = recorded
    Task.detached(priority: .userInitiated) {
      let take = SoundDSP.trim(raw)
      let analysis = take.isEmpty ? nil : SoundDSP.analyse(take)
      await MainActor.run {
        self.phase = .idle
        guard let analysis else {
          self.message = "Didn't hear anything. Get closer to the mic and make the sound again."
          return
        }
        self.take = take
        self.analysis = analysis
        if case .rolled = self.selection { self.select(.preset(.tone)) }
        self.renderAll(thenPlay: true)
      }
    }
  }

  // MARK: - Rendering

  /// Redraws quickly while a slider moves, and plays the result once it
  /// stops, so every change is heard without a stutter.
  private func scheduleRender() {
    renderWork?.cancel()
    let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.renderAll(thenPlay: false) } }
    renderWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    playWork?.cancel()
    let play = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.play() } }
    playWork = play
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: play)
  }

  // MARK: - Selection

  /// The variant of what is selected (a preset, or the roll's own).
  var variant: SoundDSP.Variant {
    switch selection {
    case .preset(let v): v
    case .rolled(let id): rolls.first { $0.id == id }?.variant ?? .tone
    }
  }

  var isRolled: Bool { if case .rolled = selection { true } else { false } }

  /// Selects a preset or a roll and puts its mix on the sliders.
  func select(_ next: Selection) {
    if selection == next { play(); return }
    selection = next
    rolling = true
    switch next {
    case .preset: mix = presetMix
    case .rolled(let id): if let r = rolls.first(where: { $0.id == id }) { mix = r.mix }
    }
    rolling = false
    play()
  }

  private func mixChanged() {
    switch selection {
    case .preset:
      presetMix = mix
      scheduleRender()
    case .rolled(let id):
      guard let i = rolls.firstIndex(where: { $0.id == id }) else { return }
      rolls[i].mix = mix
      renderRoll(id, thenPlay: false)
      playWork?.cancel()
      let play = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.play() } }
      playWork = play
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: play)
    }
  }

  // MARK: - Generate

  /// Adds a new sound beside the presets: around your take when there is
  /// one, from scratch otherwise, with its own preset and mix. The presets
  /// and earlier rolls stay as they are.
  func generate() {
    rollCount += 1
    let base = analysis.map(SoundDSP.mutate) ?? SoundDSP.randomAnalysis()
    let roll = RolledSound(number: rollCount, variant: SoundDSP.Variant.rollable.randomElement()!, analysis: base, mix: .random())
    rolls.append(roll)
    rolling = true
    selection = .rolled(roll.id)
    mix = roll.mix
    rolling = false
    renderRoll(roll.id, thenPlay: true)
  }

  func removeRoll(_ id: UUID) {
    rolls.removeAll { $0.id == id }
    if selection == .rolled(id) { select(.preset(take.isEmpty ? .tone : .clean)) }
  }

  private func renderRoll(_ id: UUID, thenPlay: Bool) {
    guard let roll = rolls.first(where: { $0.id == id }) else { return }
    let mix = roll.mix
    Task.detached(priority: .userInitiated) {
      let samples = SoundDSP.applyMix(SoundDSP.render(roll.variant, take: [], analysis: roll.analysis, mix: mix), mix: mix)
      await MainActor.run {
        guard let i = self.rolls.firstIndex(where: { $0.id == id }), self.rolls[i].mix == mix else { return }
        self.rolls[i].samples = samples
        if thenPlay { self.play() }
      }
    }
  }

  private func renderAll(thenPlay: Bool) {
    // The presets follow your take; without one there is nothing to render.
    guard let analysis, !take.isEmpty else { return }
    let take = self.take, mix = self.presetMix
    Task.detached(priority: .userInitiated) {
      var out: [SoundDSP.Variant: [Float]] = [:]
      for v in SoundDSP.Variant.allCases where !(v == .clean && take.isEmpty) {
        out[v] = SoundDSP.applyMix(SoundDSP.render(v, take: take, analysis: analysis, mix: mix), mix: mix)
      }
      let result = out
      await MainActor.run {
        guard self.presetMix == mix else { return } // a newer render is on its way
        self.rendered = result
        if thenPlay { self.play() }
      }
    }
  }

  // MARK: - Playback

  /// The samples of what is selected.
  var current: [Float]? {
    switch selection {
    case .preset(let v): rendered[v]
    case .rolled(let id): rolls.first { $0.id == id }.flatMap { $0.samples.isEmpty ? nil : $0.samples }
    }
  }

  func play() {
    guard let samples = current else { return }
    play(data: SoundDSP.wavData(samples))
  }

  func playTake() {
    guard !take.isEmpty else { return }
    play(data: SoundDSP.wavData(take))
  }

  private func play(data: Data) {
    player?.stop()
    player = try? AVAudioPlayer(data: data)
    player?.play()
  }

  // MARK: - Output

  private var currentWAV: Data? { current.map(SoundDSP.wavData) }

  /// Makes the current sound Matter's sound for `target`.
  func useForTarget() {
    guard let data = currentWAV else { return }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("matter-sound-\(UUID().uuidString).wav")
    do {
      try data.write(to: temp)
      try target.setCustom(from: temp)
      try? FileManager.default.removeItem(at: temp)
      let shape = rolls.first { selection == .rolled($0.id) }?.analysis ?? analysis
      let recipe = SoundRecipe(
        variant: variant.rawValue, generated: isRolled,
        pitchHz: Double(shape?.medianPitch ?? 0) * pow(2, mix.pitch / 12),
        duration: Double(current?.count ?? 0) / SoundDSP.rate,
        timbre: mix.timbre, brightness: mix.brightness, punch: mix.punch, space: mix.space
      )
      if let json = try? JSONEncoder().encode(recipe) {
        try? json.write(to: target.customURL.deletingPathExtension().appendingPathExtension("json"))
      }
      refreshCustomized()
      message = "“\(target.title)” now uses this sound."
      target.preview()
    } catch {
      message = "Couldn't save it: \(error.localizedDescription)"
    }
  }

  // MARK: - Sets

  /// Asks the on-device model for a name that fits the working set.
  func suggestSetName() {
    isNaming = true
    Task {
      let name = await SoundSets.suggestName()
      setName = name
      isNaming = false
    }
  }

  func saveSet() {
    guard !customized.isEmpty else {
      message = "Use at least one sound of yours before saving a set."
      return
    }
    Task {
      if setName.trimmingCharacters(in: .whitespaces).isEmpty {
        isNaming = true
        setName = await SoundSets.suggestName()
        isNaming = false
      }
      do {
        let set = try SoundSets.saveWorkingSet(named: setName.trimmingCharacters(in: .whitespaces))
        sets = SoundSets.list()
        message = "Saved the set “\(set.name)” (\(set.sounds.count) sounds)."
        setName = ""
      } catch {
        message = "Couldn't save the set: \(error.localizedDescription)"
      }
    }
  }

  func apply(_ set: SoundSet) {
    SoundSets.apply(set)
    refreshCustomized()
    message = "Matter now uses “\(set.name)”."
    MatterSound.capture.preview()
  }

  func delete(_ set: SoundSet) {
    SoundSets.delete(set)
    sets = SoundSets.list()
  }

  func reset(_ sound: MatterSound) {
    sound.resetCustom()
    refreshCustomized()
    sound.preview()
  }

  func exportWAV() {
    guard let data = currentWAV else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.wav]
    panel.nameFieldStringValue = "\(target.rawValue)-\(variant.rawValue).wav"
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try data.write(to: url); message = "Saved \(url.lastPathComponent)." } catch { message = error.localizedDescription }
  }

  /// Adds the sound to Video Producer's library (studio/library/sound/matter)
  /// and its catalog, so the studio lists and plays it.
  func sendToVideoProducer() {
    guard let data = currentWAV, let samples = current else { return }
    guard let root = VideoProducerLocation.url ?? VideoProducerLocation.choose() else { return }
    let library = root.appendingPathComponent("studio/library")
    let folder = library.appendingPathComponent("sound/matter", isDirectory: true)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    let name = "\(target.rawValue)-\(variant.rawValue)-\(stamp)"
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: folder.appendingPathComponent("\(name).wav"))
      let catalogURL = library.appendingPathComponent("catalog.json")
      if let raw = try? Data(contentsOf: catalogURL),
         var catalog = try JSONSerialization.jsonObject(with: raw) as? [String: Any] {
        var items = catalog["items"] as? [[String: Any]] ?? []
        items.append([
          "path": "matter/\(name).wav", "dur": (Double(samples.count) / SoundDSP.rate * 100).rounded() / 100,
          "sr": Int(SoundDSP.rate), "ch": 1, "pack": "Matter", "cat": "Matter",
          "use": "interfaccia", "license": "propria", "name": "\(target.title) · \(variant.title)",
        ])
        catalog["items"] = items
        var licenses = catalog["licenses"] as? [String: Any] ?? [:]
        licenses["propria"] = "Made in Matter Sound Studio"
        catalog["licenses"] = licenses
        let out = try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .withoutEscapingSlashes])
        try out.write(to: catalogURL, options: .atomic)
      }
      message = "Added to the Video Producer library as “\(name)”."
    } catch {
      message = "Couldn't add it to Video Producer: \(error.localizedDescription)"
    }
  }
}
