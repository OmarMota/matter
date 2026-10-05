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

@MainActor
final class SoundStudioState: ObservableObject {
  enum Phase: Equatable { case idle, recording, processing }

  @Published private(set) var phase: Phase = .idle
  @Published private(set) var level: Float = 0
  @Published private(set) var take: [Float] = []
  @Published private(set) var analysis: SoundDSP.Analysis?
  @Published private(set) var rendered: [SoundDSP.Variant: [Float]] = [:]
  @Published var variant: SoundDSP.Variant = .tone { didSet { play() } }
  @Published var mix = SoundDSP.Mix() { didSet { if !rolling { scheduleRender() } } }
  /// The current sound was rolled by Generate (from scratch when no take).
  @Published private(set) var generated = false
  @Published private(set) var sets: [SoundSet] = []
  @Published var setName = ""
  @Published private(set) var isNaming = false
  private var rolling = false
  /// The analysis of the recorded take, kept so every roll starts from it.
  private var takeAnalysis: SoundDSP.Analysis?
  private var playWork: DispatchWorkItem?
  @Published var target: MatterSound = .capture
  @Published private(set) var message: String?
  @Published private(set) var customized: Set<MatterSound> = []
  @Published private(set) var disabled: Set<MatterSound> = []

  private let engine = AVAudioEngine()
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
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0,
          let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SoundDSP.rate, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: format, to: mono) else {
      message = "No microphone input."
      return
    }
    input.removeTap(onBus: 0)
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
      message = "Couldn't open the microphone: \(error.localizedDescription)"
      return
    }
    phase = .recording
    recordStart = Date()
    stopTimer = Timer.scheduledTimer(withTimeInterval: Self.maxSeconds, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.stopRecording() }
    }
  }

  func stopRecording() {
    guard phase == .recording else { return }
    stopTimer?.invalidate()
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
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
        self.takeAnalysis = analysis
        self.generated = false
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

  // MARK: - Generate

  /// Rolls a new sound: around your take when there is one, from scratch
  /// otherwise. Keep rolling until something works, then use it.
  func generate() {
    let base = takeAnalysis.map(SoundDSP.mutate) ?? SoundDSP.randomAnalysis()
    rolling = true
    mix = SoundDSP.Mix.random()
    rolling = false
    variant = [SoundDSP.Variant.tone, .pluck, .air, .blend].randomElement()!
    analysis = base
    generated = true
    renderAll(thenPlay: true)
  }

  private func renderAll(thenPlay: Bool) {
    // A rolled sound needs no take; Clean (your voice) does.
    guard let analysis, !take.isEmpty || generated else { return }
    let take = self.take, mix = self.mix
    Task.detached(priority: .userInitiated) {
      var out: [SoundDSP.Variant: [Float]] = [:]
      for v in SoundDSP.Variant.allCases where !(v == .clean && take.isEmpty) {
        out[v] = SoundDSP.applyMix(SoundDSP.render(v, take: take, analysis: analysis, mix: mix), mix: mix)
      }
      let result = out
      await MainActor.run {
        guard self.mix == mix else { return } // a newer render is on its way
        self.rendered = result
        if thenPlay { self.play() }
      }
    }
  }

  // MARK: - Playback

  func play(_ which: SoundDSP.Variant? = nil) {
    guard let samples = rendered[which ?? variant] else { return }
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

  private var currentWAV: Data? { rendered[variant].map(SoundDSP.wavData) }

  /// Makes the current sound Matter's sound for `target`.
  func useForTarget() {
    guard let data = currentWAV else { return }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("matter-sound-\(UUID().uuidString).wav")
    do {
      try data.write(to: temp)
      try target.setCustom(from: temp)
      try? FileManager.default.removeItem(at: temp)
      let recipe = SoundRecipe(
        variant: variant.rawValue, generated: generated,
        pitchHz: Double(analysis?.medianPitch ?? 0) * pow(2, mix.pitch / 12),
        duration: Double(rendered[variant]?.count ?? 0) / SoundDSP.rate,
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
    guard let data = currentWAV, let samples = rendered[variant] else { return }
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
