//
//  SoundDSP.swift
//  Matter
//
//  Turns a vocal imitation into clean sounds. A take is trimmed, analysed
//  every 5 ms (loudness envelope, pitch by YIN, brightness as spectral
//  centroid, how noisy it is), cut into its notes — each syllable, tap or
//  whistled note, with its own pitch, loudness, length and brightness — and
//  re-synthesised from that:
//
//    Clean    your voice, filtered, gated, compressed
//    Tone     a clean oscillator that follows your pitch and loudness
//    Blend    Tone and filtered noise, mixed by how voiced the take was
//
//  and the instruments, which play the take's notes, one strike each, in
//  their own register (the melody is kept, moved by whole octaves):
//
//    Pluck    a struck string, with each note's attack
//    Chime    a bell: inharmonic partials, long decay
//    Marimba  a wooden bar: few partials, short and round
//    Glass    two close sines, beating into a shimmer
//    Blip     a short square-ish note, a little drop at the end
//    Pop      a bubble: a quick fall in pitch, or a rise where yours rose
//    Click    a tight burst, no pitch
//
//  Then a mix: pitch, length, brightness, body, space, punch, level.
//  Everything is mono Float at `rate`, offline (takes are a few seconds).
//

import Accelerate
import Foundation

nonisolated enum SoundDSP {
  static let rate: Double = 48_000
  static let hop = 240 // 5 ms

  struct Analysis: Sendable {
    var envelope: [Float]   // RMS per hop, 0…1
    var pitch: [Float]      // Hz per hop, 0 where unvoiced
    var centroid: [Float]   // Hz per hop
    var voicedShare: Float  // 0…1, energy-weighted
    var medianPitch: Float
    var duration: Double

    var summary: String {
      let pitch = medianPitch > 0 ? "\(Int(medianPitch)) Hz" : "unpitched"
      let count = SoundDSP.notes(self).count
      return String(format: "%.2f s · %@ · %d%% voiced · %d %@", duration, pitch, Int(voicedShare * 100), count, count == 1 ? "note" : "notes")
    }
  }

  /// One sound inside a take: a syllable, a tap, a whistled note.
  struct Note: Sendable, Equatable {
    var start: Double      // seconds from the start of the take
    var length: Double     // how long it stayed above a third of its peak
    var attack: Double     // seconds from its start to its peak
    var pitch: Float       // Hz, 0 when it had no pitch
    var glide: Float       // where its pitch ended over where it began
    var level: Float       // its peak, 0…1 of the take's
    var brightness: Float  // spectral centroid, Hz
  }

  enum Variant: String, CaseIterable, Identifiable, Sendable {
    case clean, tone, pluck, blend, chime, marimba, glass, blip, pop, click
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var detail: String {
      switch self {
      case .clean: "Your voice, cleaned and tightened"
      case .tone: "A pure tone that follows your pitch"
      case .pluck: "Your notes plucked, with your attack"
      case .blend: "Tone and breath, as voiced as you were"
      case .chime: "Your notes on a bell, long and bright"
      case .marimba: "Your notes on a wooden bar, short and round"
      case .glass: "Your notes on glass, shimmering"
      case .blip: "A digital blip for each note"
      case .pop: "A bubble for each note"
      case .click: "A tight click for each note, no pitch"
      }
    }
    /// What Generate can roll: everything but your own voice.
    static var rollable: [Variant] { allCases.filter { $0 != .clean } }
  }

  struct Mix: Equatable, Sendable {
    var pitch: Double = 0        // semitones, -12…12
    var length: Double = 100     // %, 50…200
    var brightness: Double = 70  // 0…100 (low-pass from 1 kHz to 18 kHz)
    var body: Double = 0         // dB at 180 Hz, -9…9
    var space: Double = 0        // 0…100 (a short room)
    var punch: Double = 15       // 0…100 (drive)
    var level: Double = -1       // peak dBFS, -18…-1
    var timbre: Double = 25      // 0…100: pure and round → rich and edgy

    /// A roll of the dice, kept inside what still sounds like an interface.
    static func random() -> Mix {
      Mix(pitch: Double(Int.random(in: -7...7)), length: Double(Int.random(in: 12...32) * 5),
          brightness: Double.random(in: 25...100).rounded(), body: Double(Int.random(in: -6...6)),
          space: Bool.random() ? 0 : Double.random(in: 5...35).rounded(), punch: Double.random(in: 0...60).rounded(),
          level: -1, timbre: Double.random(in: 0...100).rounded())
    }
  }

  /// A made-up "take": the shape a vocal imitation would have, from random
  /// draws (attack, length, pitch contour, brightness), for generating
  /// sounds without recording anything.
  static func randomAnalysis() -> Analysis {
    let duration = Double.random(in: 0.06...0.45)
    let hops = max(4, Int(duration * rate) / hop)
    let attack = Double.random(in: 0.002...0.04), peakAt = Double.random(in: 0...0.3)
    let decayShape = Double.random(in: 1.5...6)
    let f0 = Float(pow(2, Double.random(in: log2(180)...log2(1600))))
    let ratio = Float(pow(2, Double.random(in: -1.2...1.2)))
    let curve = Float.random(in: 0.3...2.5)
    let voiced = Float.random(in: 0...1) < 0.8
    var envelope = [Float](repeating: 0, count: hops), pitch = envelope, centroid = envelope
    let bright = Float.random(in: 900...7000)
    for i in 0..<hops {
      let x = Double(i) / Double(hops - 1)
      let t = x * duration
      let rise = min(1, t / attack)
      let fall = x < peakAt ? 1 : pow(1 - (x - peakAt) / (1 - peakAt + 1e-6), decayShape)
      envelope[i] = Float(rise * max(0, fall))
      pitch[i] = voiced ? f0 * (1 + (ratio - 1) * pow(Float(x), curve)) : 0
      centroid[i] = bright * (0.7 + 0.6 * Float(1 - x))
    }
    let median = voiced ? f0 * (1 + (ratio - 1) * 0.5) : 0
    return Analysis(envelope: envelope, pitch: pitch, centroid: centroid,
                    voicedShare: voiced ? Float.random(in: 0.5...1) : 0, medianPitch: median, duration: duration)
  }

  /// The take's own shape, pushed a little: pitch, contour and length move.
  static func mutate(_ a: Analysis) -> Analysis {
    var b = a
    let shift = Float(pow(2, Double.random(in: -0.6...0.6)))
    let bend = Float.random(in: -0.4...0.4)
    for i in 0..<b.pitch.count where b.pitch[i] > 0 {
      let x = Float(i) / Float(max(1, b.pitch.count - 1))
      b.pitch[i] *= shift * (1 + bend * x)
    }
    b.medianPitch *= shift
    b.centroid = b.centroid.map { $0 * Float.random(in: 0.7...1.4) }
    return b
  }

  // MARK: - Trim

  /// Cuts the silence before and after the sound, keeping 10 ms before the
  /// attack and 40 ms after the tail.
  static func trim(_ x: [Float]) -> [Float] {
    let env = envelope(x)
    guard let peak = env.max(), peak > 0.002 else { return [] }
    let gate = max(peak * 0.06, 0.004)
    guard let first = env.firstIndex(where: { $0 > gate }), let last = env.lastIndex(where: { $0 > gate }) else { return [] }
    let start = max(0, first * hop - 480)
    let end = min(x.count, (last + 1) * hop + 1920)
    return Array(x[start..<end])
  }

  // MARK: - Analysis

  static func analyse(_ x: [Float]) -> Analysis {
    let env = envelope(x)
    let peak = env.max() ?? 1
    let normalized = env.map { $0 / max(peak, 1e-6) }
    var pitch = [Float](repeating: 0, count: env.count)
    var centroid = [Float](repeating: 0, count: env.count)
    // A short window follows a pitch that moves; where it finds none, a long
    // one (two periods of a 70 Hz speaking voice) is tried.
    let window = 1024, longWindow = 2048
    for i in 0..<env.count where normalized[i] > 0.05 {
      let start = i * hop
      guard start + window <= x.count else { break }
      let frame = Array(x[start..<start + window])
      pitch[i] = yin(frame)
      if pitch[i] == 0, start + longWindow <= x.count { pitch[i] = yin(Array(x[start..<start + longWindow])) }
      centroid[i] = spectralCentroid(frame)
    }
    // Fill unvoiced gaps inside the sound with the nearest pitch, for the oscillator.
    var energyTotal: Float = 0, voicedEnergy: Float = 0
    for i in 0..<env.count {
      energyTotal += normalized[i]
      if pitch[i] > 0 { voicedEnergy += normalized[i] }
    }
    let voiced = pitch.filter { $0 > 0 }.sorted()
    let median = voiced.isEmpty ? 0 : voiced[voiced.count / 2]
    // Spread centroid into silent hops so the filter does not jump.
    var lastC: Float = 2000
    for i in 0..<centroid.count { if centroid[i] > 0 { lastC = centroid[i] } else { centroid[i] = lastC } }
    return Analysis(
      envelope: normalized, pitch: pitch, centroid: centroid,
      voicedShare: energyTotal > 0 ? voicedEnergy / energyTotal : 0,
      medianPitch: median, duration: Double(x.count) / rate
    )
  }

  static func envelope(_ x: [Float]) -> [Float] {
    let count = x.count / hop
    var env = [Float](repeating: 0, count: max(count, 1))
    x.withUnsafeBufferPointer { p in
      for i in 0..<count {
        var rms: Float = 0
        vDSP_rmsqv(p.baseAddress! + i * hop, 1, &rms, vDSP_Length(hop))
        env[i] = rms
      }
    }
    // Smooth (attack fast, release slower) so it reads as a shape, not noise.
    var y: Float = 0
    for i in 0..<env.count {
      let k: Float = env[i] > y ? 0.6 : 0.25
      y += (env[i] - y) * k
      env[i] = y
    }
    return env
  }

  /// YIN fundamental estimate, 70–1500 Hz; 0 when not periodic enough.
  static func yin(_ frame: [Float], threshold: Float = 0.15) -> Float {
    let half = frame.count / 2
    let minLag = Int(rate / 1500), maxLag = min(half - 1, Int(rate / 70))
    var d = [Float](repeating: 0, count: maxLag + 1)
    var diff = [Float](repeating: 0, count: half)
    frame.withUnsafeBufferPointer { p in
      for lag in 1...maxLag {
        var sum: Float = 0
        vDSP_vsub(p.baseAddress! + lag, 1, p.baseAddress!, 1, &diff, 1, vDSP_Length(half))
        vDSP_svesq(diff, 1, &sum, vDSP_Length(half))
        d[lag] = sum
      }
    }
    var running: Float = 0
    var cmnd = [Float](repeating: 1, count: maxLag + 1)
    for lag in 1...maxLag {
      running += d[lag]
      cmnd[lag] = running > 0 ? d[lag] * Float(lag) / running : 1
    }
    var lag = minLag
    while lag < maxLag {
      if cmnd[lag] < threshold {
        while lag + 1 < maxLag && cmnd[lag + 1] < cmnd[lag] { lag += 1 }
        // Parabolic refinement.
        let a = cmnd[lag - 1], b = cmnd[lag], c = cmnd[lag + 1]
        let shift = (a - c) / (2 * (a - 2 * b + c))
        let refined = Float(lag) + (shift.isFinite ? shift : 0)
        return Float(rate) / refined
      }
      lag += 1
    }
    return 0
  }

  static func spectralCentroid(_ frame: [Float]) -> Float {
    let n = frame.count
    let log2n = vDSP_Length(log2(Float(n)))
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
    defer { vDSP_destroy_fftsetup(setup) }
    var windowed = [Float](repeating: 0, count: n)
    var hann = [Float](repeating: 0, count: n)
    vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
    vDSP_vmul(frame, 1, hann, 1, &windowed, 1, vDSP_Length(n))
    var real = [Float](repeating: 0, count: n / 2), imag = [Float](repeating: 0, count: n / 2)
    var mags = [Float](repeating: 0, count: n / 2)
    real.withUnsafeMutableBufferPointer { r in
      imag.withUnsafeMutableBufferPointer { i in
        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        windowed.withUnsafeBytes { raw in
          vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
      }
    }
    var weighted: Float = 0, total: Float = 0
    for k in 1..<n / 2 {
      let f = Float(k) * Float(rate) / Float(n)
      weighted += f * mags[k]; total += mags[k]
    }
    return total > 0 ? weighted / total : 0
  }

  // MARK: - Re-synthesis

  /// The variant, before the mix. `length` stretches the analysis (not the voice).
  static func render(_ variant: Variant, take: [Float], analysis a: Analysis, mix: Mix) -> [Float] {
    let stretch = max(0.5, min(2, mix.length / 100))
    let pitchFactor = Float(pow(2, mix.pitch / 12))
    switch variant {
    case .clean:
      return cleanVoice(take, pitchFactor: pitchFactor)
    case .tone:
      return tone(a, stretch: stretch, pitchFactor: pitchFactor, mix: mix)
    case .pluck:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 220) { n, f in
        pluck(frequency: f, attack: max(0.001, min(0.03, n.attack * 0.5)), decay: max(0.03, n.length * 0.6) * stretch, timbre: mix.timbre)
      }
    case .chime:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 520) { n, f in
        struck(frequency: f, partials: [(1, 1), (2.76, 0.5), (5.40, 0.25), (8.93, 0.12)], decay: 0.7 * held(n) * stretch, attack: 0.002, tilt: tilt(n))
      }
    case .marimba:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 300) { n, f in
        struck(frequency: f, partials: [(1, 1), (3.93, 0.35), (9.2, 0.1)], decay: 0.22 * held(n) * stretch, attack: 0.003, tilt: tilt(n))
      }
    case .glass:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 800) { n, f in
        glass(frequency: f, decay: 0.5 * held(n) * stretch)
      }
    case .blip:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 600) { n, f in
        blip(frequency: f, length: 0.07 * held(n) * stretch, timbre: mix.timbre)
      }
    case .pop:
      return play(a, stretch: stretch, pitchFactor: pitchFactor, register: 300) { n, f in
        pop(frequency: f, length: 0.09 * held(n) * stretch, rising: n.glide > 1.06)
      }
    case .click:
      return play(a, stretch: stretch, pitchFactor: 1, register: 0) { n, _ in
        click(length: 0.018 * stretch, centre: Double(max(1500, min(6000, n.brightness))))
      }
    case .blend:
      let t = tone(a, stretch: stretch, pitchFactor: pitchFactor, mix: mix)
      let n = air(a, stretch: stretch)
      let v = a.voicedShare
      return (0..<max(t.count, n.count)).map { i in
        (i < t.count ? t[i] * v : 0) + (i < n.count ? n[i] * (1 - v) * 0.8 : 0)
      }
    }
  }

  /// Envelope (and other curves) read at time `t` seconds of the stretched sound.
  private static func curve(_ c: [Float], at t: Double, stretch: Double) -> Float {
    let pos = t / stretch * rate / Double(hop)
    let i = Int(pos), f = Float(pos - Double(i))
    guard i + 1 < c.count else { return i < c.count ? c[i] : 0 }
    return c[i] + (c[i + 1] - c[i]) * f
  }

  private static func filledPitch(_ a: Analysis) -> [Float] {
    var p = a.pitch
    let fallback = a.medianPitch > 0 ? a.medianPitch : 660
    var last: Float = 0
    for i in 0..<p.count { if p[i] > 0 { last = p[i] } else { p[i] = last } }
    var next: Float = 0
    for i in stride(from: p.count - 1, through: 0, by: -1) { if p[i] > 0 { next = p[i] } else { p[i] = next } }
    // Smooth pitch so YIN jitter does not warble.
    var y = p.first(where: { $0 > 0 }) ?? fallback
    for i in 0..<p.count {
      let target = p[i] > 0 ? p[i] : fallback
      y += (target - y) * 0.35
      p[i] = y
    }
    return p
  }

  /// One cycle's worth of harmonics: 0 is near-sine, 100 is bright and
  /// square-ish (odd harmonics up), with a touch of even ones in between.
  static func harmonics(_ phase: Double, timbre: Double) -> Float {
    let t = timbre / 100
    var v = sin(phase)
    v += (0.28 * (1 - t) + 0.15 * t) * sin(2 * phase)
    v += (0.08 + 0.33 * t) * sin(3 * phase)
    v += 0.2 * t * sin(5 * phase) + 0.14 * t * sin(7 * phase) + 0.08 * t * t * sin(9 * phase)
    return Float(v / (1 + 0.6 * t))
  }

  static func tone(_ a: Analysis, stretch: Double, pitchFactor: Float, mix: Mix) -> [Float] {
    let pitch = filledPitch(a)
    let count = Int(a.duration * stretch * rate)
    var out = [Float](repeating: 0, count: count)
    var phase: Double = 0
    for i in 0..<count {
      let t = Double(i) / rate
      let f = Double(curve(pitch, at: t, stretch: stretch) * pitchFactor)
      phase += 2 * .pi * f / rate
      let e = curve(a.envelope, at: t, stretch: stretch)
      out[i] = harmonics(phase, timbre: mix.timbre) * e * 0.7
    }
    return out
  }

  // MARK: - Notes

  /// The take cut into its notes: a new one wherever the loudness climbs
  /// again after falling to about half. Speech gives one per syllable, a tap
  /// or a single "pop" just one.
  static func notes(_ a: Analysis) -> [Note] {
    let env = a.envelope
    guard !env.isEmpty else { return [] }
    let minGap = Int(0.07 * rate) / hop
    var onsets: [Int] = []
    var armed = true, valley: Float = 0, valleyAt = 0, peak: Float = 0
    for (i, e) in env.enumerated() {
      if armed {
        if e < valley { valley = e; valleyAt = i }
        if e > 0.1, e > valley + 0.12, onsets.last.map({ valleyAt - $0 >= minGap }) ?? true {
          onsets.append(valleyAt)
          armed = false; peak = e
        }
      } else if e > peak {
        peak = e
      } else if e < peak * 0.55 {
        armed = true; valley = e; valleyAt = i
      }
    }
    if onsets.isEmpty { onsets = [0] }

    var found: [Note] = []
    for (k, start) in onsets.enumerated() {
      let end = k + 1 < onsets.count ? onsets[k + 1] : env.count
      guard end > start else { continue }
      let segment = env[start..<end]
      let peak = segment.max() ?? 0
      let peakAt = segment.firstIndex(of: peak) ?? start
      var voiced: [Float] = [], weight: Float = 0, bright: Float = 0, heldHops = 0
      for i in start..<end {
        if env[i] > peak / 3 { heldHops += 1 }
        if env[i] > peak * 0.3, i < a.pitch.count, a.pitch[i] > 0 { voiced.append(a.pitch[i]) }
        if i < a.centroid.count { bright += a.centroid[i] * env[i]; weight += env[i] }
      }
      var glide: Float = 1
      if voiced.count >= 6 {
        let third = voiced.count / 3
        let head = voiced.prefix(third).reduce(0, +) / Float(third), tail = voiced.suffix(third).reduce(0, +) / Float(third)
        glide = tail / head
      }
      found.append(Note(
        start: Double(start * hop) / rate, length: Double(heldHops * hop) / rate, attack: Double((peakAt - start) * hop) / rate,
        pitch: voiced.isEmpty ? 0 : voiced.sorted()[voiced.count / 2], glide: glide, level: peak,
        brightness: weight > 0 ? bright / weight : 2500))
    }
    // Leave out what was barely there, and keep it to a phrase: the loudest eight.
    let loudest = found.map(\.level).max() ?? 1
    var kept = found.filter { $0.level >= loudest * 0.15 }
    if kept.count > 8 {
      let floor = kept.map(\.level).sorted(by: >)[7]
      kept = Array(kept.filter { $0.level >= floor }.prefix(8))
    }
    return kept
  }

  /// The instruments: each note of the take struck once, at its own time,
  /// pitch and loudness. `register` is the bottom of the octave the take's
  /// median pitch is moved into (0 for sounds without a pitch); every note
  /// moves by the same octaves, so the melody you made is the one you hear.
  private static func play(_ a: Analysis, stretch: Double, pitchFactor: Float, register: Float, voice: (Note, Double) -> [Float]) -> [Float] {
    let base = a.medianPitch > 0 ? a.medianPitch : 660
    var octaves: Float = 1
    if register > 0 {
      while base * octaves < register { octaves *= 2 }
      while base * octaves >= register * 2 { octaves /= 2 }
    }
    var out: [Float] = []
    for note in notes(a) {
      // A note read an octave off (YIN's usual slip) is pulled back beside the others.
      var pitch = note.pitch > 0 ? note.pitch : base
      while pitch > base * 1.9 { pitch /= 2 }
      while pitch < base / 1.9 { pitch *= 2 }
      let samples = voice(note, Double(pitch * octaves * pitchFactor))
      let offset = Int(note.start * stretch * rate)
      let gain = 0.35 + 0.65 * note.level
      if out.count < offset + samples.count { out += [Float](repeating: 0, count: offset + samples.count - out.count) }
      for (i, s) in samples.enumerated() { out[offset + i] += s * gain }
    }
    return out
  }

  /// How long a note rings, against a plain 200 ms syllable: held notes ring
  /// longer, clipped ones shorter.
  private static func held(_ n: Note) -> Double { max(0.6, min(1.4, n.length / 0.2)) }

  /// How much the upper partials get: more for a bright, hissy note.
  private static func tilt(_ n: Note) -> Double { Double(max(0.6, min(1.5, n.brightness / 2000))) }

  static func pluck(frequency f: Double, attack: Double, decay: Double, timbre: Double) -> [Float] {
    let count = Int((attack + decay * 5) * rate)
    var out = [Float](repeating: 0, count: count)
    var noiseState: Float = 0
    for i in 0..<count {
      let t = Double(i) / rate
      let env = min(1, t / attack) * exp(-max(0, t - attack) / decay)
      let body = Double(harmonics(2 * .pi * f * t, timbre: timbre * exp(-t / (decay * 0.5))))
      // A 3 ms click on the strike.
      let n = Float.random(in: -1...1)
      noiseState += (n - noiseState) * 0.5
      let click = t < 0.003 ? Double(noiseState) * (1 - t / 0.003) * 0.5 : 0
      out[i] = Float(body * env * 0.7 + click)
    }
    return out
  }

  /// A struck body: each partial (ratio, amplitude) rings and dies, the
  /// higher ones faster. Chime and Marimba differ only in their partials.
  static func struck(frequency f: Double, partials: [(Double, Double)], decay tau: Double, attack: Double, tilt: Double) -> [Float] {
    let count = Int((attack + tau * 5) * rate)
    var out = [Float](repeating: 0, count: count)
    let amps = partials.enumerated().map { $1.1 * pow(tilt, Double($0)) }
    let total = amps.reduce(0, +)
    for i in 0..<count {
      let t = Double(i) / rate
      let rise = min(1, t / attack)
      var v = 0.0
      for (k, (ratio, _)) in partials.enumerated() where f * ratio < rate * 0.45 {
        v += amps[k] * sin(2 * .pi * f * ratio * t) * exp(-t / (tau / (1 + Double(k) * 0.9)))
      }
      out[i] = Float(v / total * rise * 0.8)
    }
    return out
  }

  static func glass(frequency f: Double, decay tau: Double) -> [Float] {
    let count = Int(tau * 5 * rate)
    return (0..<count).map { i in
      let t = Double(i) / rate
      let env = min(1, t / 0.004) * exp(-t / tau)
      let v = sin(2 * .pi * f * t) + sin(2 * .pi * f * 1.0045 * t) + 0.3 * sin(2 * .pi * f * 3.01 * t) * exp(-t / (tau * 0.3))
      return Float(v / 2.3 * env * 0.8)
    }
  }

  static func blip(frequency f: Double, length: Double, timbre: Double) -> [Float] {
    let count = Int((length + 0.01) * rate)
    var phase = 0.0
    return (0..<count).map { i in
      let t = Double(i) / rate
      let drop = t > length * 0.7 ? 0.82 : 1 // the last third steps down
      phase += 2 * .pi * f * drop / rate
      let gate = min(1, t / 0.002) * (t < length ? 1 : max(0, 1 - (t - length) / 0.008))
      return harmonics(phase, timbre: max(65, timbre)) * Float(gate) * 0.6
    }
  }

  /// A bubble: the pitch falls from 2.4× to 0.9×, or climbs the same way
  /// when the note itself went up.
  static func pop(frequency f: Double, length: Double, rising: Bool) -> [Float] {
    let count = Int(length * 1.6 * rate)
    var phase = 0.0
    return (0..<count).map { i in
      let t = Double(i) / rate
      let k = min(1, t / length)
      let fall = 1 - pow(1 - k, 3)
      phase += 2 * .pi * f * (rising ? 0.9 + 1.5 * fall : 2.4 - 1.5 * fall) / rate
      let env = min(1, t / 0.0015) * exp(-t / (length * 0.45))
      return Float(sin(phase) * env * 0.9)
    }
  }

  static func click(length: Double, centre: Double) -> [Float] {
    let count = Int(length * 1.5 * rate)
    var bp = Biquad(.bandpass(frequency: centre, q: 1.6))
    return (0..<count).map { i in
      let t = Double(i) / rate
      let env = exp(-t / (length * 0.25))
      let tick = t < 0.0012 ? sin(2 * .pi * 3200 * t) * 0.6 : 0
      return Float(Double(bp.process(Float.random(in: -1...1))) * 2.2 * env + tick)
    }
  }

  static func air(_ a: Analysis, stretch: Double) -> [Float] {
    let count = Int(a.duration * stretch * rate)
    var out = [Float](repeating: 0, count: count)
    var bp = Biquad()
    for i in 0..<count {
      let t = Double(i) / rate
      if i % 64 == 0 {
        let c = Double(max(300, min(9000, curve(a.centroid, at: t, stretch: stretch))))
        bp = bp.retuned(.bandpass(frequency: c, q: 1.1))
      }
      let e = curve(a.envelope, at: t, stretch: stretch)
      out[i] = bp.process(Float.random(in: -1...1)) * e * 1.6
    }
    return out
  }

  static func cleanVoice(_ x: [Float], pitchFactor: Float) -> [Float] {
    var y = x
    if pitchFactor != 1 { y = resample(y, factor: pitchFactor) }
    var hp = Biquad(.highpass(frequency: 110, q: 0.7))
    y = y.map { hp.process($0) }
    // Downward expander: what is under 6% of the peak envelope fades away.
    let env = envelope(y)
    let peak = env.max() ?? 1
    for i in 0..<y.count {
      let e = env[min(env.count - 1, i / hop)] / max(peak, 1e-6)
      let g = e < 0.06 ? Float(pow(Double(e / 0.06), 2)) : 1
      y[i] *= g
    }
    return compress(y, threshold: 0.25, ratio: 4)
  }

  // MARK: - Mix

  static func applyMix(_ x: [Float], mix: Mix) -> [Float] {
    var y = x
    // Brightness: low-pass from 1 kHz (0) to 18 kHz (100).
    let cutoff = 1000 * pow(18, mix.brightness / 100)
    var lp = Biquad(.lowpass(frequency: cutoff, q: 0.7))
    y = y.map { lp.process($0) }
    // Body: a bell at 180 Hz.
    if abs(mix.body) > 0.1 {
      var bell = Biquad(.peak(frequency: 180, q: 0.9, gain: mix.body))
      y = y.map { bell.process($0) }
    }
    // Punch: soft drive, then level back.
    if mix.punch > 0 {
      let drive = Float(1 + mix.punch / 100 * 3)
      let norm = tanh(drive)
      y = y.map { tanh($0 * drive) / norm }
    }
    // Space: a short, dark room (Schroeder: 4 combs, 2 all-passes).
    if mix.space > 0 { y = room(y, wet: Float(mix.space / 100) * 0.45) }
    // Level: peak to the target, 4 ms fade in, 15 ms fade out.
    let peak = y.map { abs($0) }.max() ?? 0
    if peak > 0 {
      let gain = Float(pow(10, mix.level / 20)) / peak
      y = y.map { $0 * gain }
    }
    let fadeIn = min(y.count, Int(0.004 * rate)), fadeOut = min(y.count, Int(0.015 * rate))
    for i in 0..<fadeIn { y[i] *= Float(i) / Float(fadeIn) }
    for i in 0..<fadeOut { y[y.count - 1 - i] *= Float(i) / Float(fadeOut) }
    return y
  }

  static func compress(_ x: [Float], threshold: Float, ratio: Float) -> [Float] {
    var env: Float = 0
    let attack: Float = 1 - exp(-1 / Float(0.003 * rate)), release: Float = 1 - exp(-1 / Float(0.08 * rate))
    let peak = x.map { abs($0) }.max() ?? 1
    return x.map { s in
      let level = abs(s) / max(peak, 1e-6)
      env += (level - env) * (level > env ? attack : release)
      let gain = env > threshold ? pow(threshold / env, 1 - 1 / ratio) : 1
      return s * gain
    }
  }

  static func room(_ x: [Float], wet: Float) -> [Float] {
    let tail = Int(0.35 * rate)
    var y = x + [Float](repeating: 0, count: tail)
    let combs = [1557, 1617, 1491, 1422].map { Int(Double($0) * rate / 44_100) }
    var out = [Float](repeating: 0, count: y.count)
    for d in combs {
      var buf = [Float](repeating: 0, count: d), idx = 0, low: Float = 0
      for i in 0..<y.count {
        let v = buf[idx]
        low += (v - low) * 0.35 // damping
        buf[idx] = y[i] + low * 0.72
        out[i] += v * 0.25
        idx = (idx + 1) % d
      }
    }
    for d in [225, 556].map({ Int(Double($0) * rate / 44_100) }) {
      var buf = [Float](repeating: 0, count: d), idx = 0
      for i in 0..<out.count {
        let b = buf[idx]
        let v = -out[i] + b
        buf[idx] = out[i] + b * 0.5
        out[i] = v
        idx = (idx + 1) % d
      }
    }
    for i in 0..<y.count { y[i] = y[i] * (1 - wet * 0.5) + out[i] * wet }
    return y
  }

  static func resample(_ x: [Float], factor: Float) -> [Float] {
    let count = Int(Float(x.count) / factor)
    return (0..<count).map { i in
      let pos = Float(i) * factor
      let j = Int(pos), f = pos - Float(j)
      guard j + 1 < x.count else { return j < x.count ? x[j] : 0 }
      return x[j] + (x[j + 1] - x[j]) * f
    }
  }

  // MARK: - WAV

  static func wavData(_ x: [Float]) -> Data {
    var data = Data()
    let samples = x.map { Int16(max(-1, min(1, $0)) * 32767) }
    let byteCount = UInt32(samples.count * 2)
    func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36) + byteCount)
    data.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(1))
    le(UInt32(rate)); le(UInt32(rate * 2)); le(UInt16(2)); le(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); le(byteCount)
    samples.withUnsafeBufferPointer { p in data.append(UnsafeBufferPointer(start: UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: UInt8.self), count: samples.count * 2)) }
    return data
  }
}

/// A biquad (RBJ cookbook), direct form I.
nonisolated struct Biquad: Sendable {
  enum Kind { case lowpass(frequency: Double, q: Double), highpass(frequency: Double, q: Double), bandpass(frequency: Double, q: Double), peak(frequency: Double, q: Double, gain: Double) }
  private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
  private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

  init() {}
  init(_ kind: Kind) { setCoefficients(kind) }

  func retuned(_ kind: Kind) -> Biquad { var c = self; c.setCoefficients(kind); return c }

  private mutating func setCoefficients(_ kind: Kind) {
    let fs = SoundDSP.rate
    func w(_ f: Double) -> Double { 2 * .pi * min(f, fs * 0.45) / fs }
    var nb0 = 1.0, nb1 = 0.0, nb2 = 0.0, na0 = 1.0, na1 = 0.0, na2 = 0.0
    switch kind {
    case .lowpass(let f, let q):
      let o = w(f), al = sin(o) / (2 * q), c = cos(o)
      nb0 = (1 - c) / 2; nb1 = 1 - c; nb2 = (1 - c) / 2; na0 = 1 + al; na1 = -2 * c; na2 = 1 - al
    case .highpass(let f, let q):
      let o = w(f), al = sin(o) / (2 * q), c = cos(o)
      nb0 = (1 + c) / 2; nb1 = -(1 + c); nb2 = (1 + c) / 2; na0 = 1 + al; na1 = -2 * c; na2 = 1 - al
    case .bandpass(let f, let q):
      let o = w(f), al = sin(o) / (2 * q), c = cos(o)
      nb0 = al; nb1 = 0; nb2 = -al; na0 = 1 + al; na1 = -2 * c; na2 = 1 - al
    case .peak(let f, let q, let gain):
      let o = w(f), al = sin(o) / (2 * q), c = cos(o), A = pow(10, gain / 40)
      nb0 = 1 + al * A; nb1 = -2 * c; nb2 = 1 - al * A; na0 = 1 + al / A; na1 = -2 * c; na2 = 1 - al / A
    }
    b0 = Float(nb0 / na0); b1 = Float(nb1 / na0); b2 = Float(nb2 / na0); a1 = Float(na1 / na0); a2 = Float(na2 / na0)
  }

  mutating func process(_ x: Float) -> Float {
    let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
    x2 = x1; x1 = x; y2 = y1; y1 = y
    return y
  }
}
