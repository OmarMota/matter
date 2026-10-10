//
//  VideoEditorTakeProcessor.swift
//  Matter
//
//  The Audio Producer's chain for a take recorded on the timeline (a voice-over
//  or foley), mono 48 kHz, offline and deterministic:
//
//    high-pass → noise reduction (a soft expander under the room's level) →
//    gate between phrases → de-esser → voice EQ → compressor → loudness
//
//  The room's level is read from the take's countdown (silence by design), or
//  from its quietest moments when there is none. Voice ends at -16 LUFS
//  (Radio -14) under a -1.5 dBFS ceiling; foley is peak-normalised to -1 dBFS,
//  because a single knock has no meaningful loudness. Every step can be
//  switched off; all off is the take as recorded.
//

import Foundation

nonisolated enum VideoEditorTakeProcessor {
  static let rate: Double = 48_000

  enum Kind: String, Codable, Hashable, Sendable {
    case voice
    case foley
  }

  enum Preset: String, Codable, Hashable, CaseIterable, Sendable {
    case podcast, natural, radio
    case clean, tight, raw

    var kind: Kind {
      switch self {
      case .podcast, .natural, .radio: .voice
      case .clean, .tight, .raw: .foley
      }
    }

    static func presets(for kind: Kind) -> [Preset] {
      allCases.filter { $0.kind == kind }
    }

    static func `default`(for kind: Kind) -> Preset {
      kind == .voice ? .podcast : .clean
    }
  }

  enum Step: String, Codable, Hashable, CaseIterable, Sendable {
    case highPass, noise, gate, deEss, eq, compressor, loudness

    static func steps(for kind: Kind) -> [Step] {
      kind == .voice ? allCases : [.highPass, .noise, .gate, .compressor, .loudness]
    }
  }

  /// What each preset sets; a step a preset does not use is left out.
  struct Settings: Equatable, Sendable {
    var highPass: Double
    var noiseRangeDB: Double
    var gateRangeDB: Double?
    var deEss: Double?
    var eq: (low: Double, presence: Double, air: Double)?
    var compressor: (threshold: Double, ratio: Double)
    /// LUFS for voice, nil for a peak normalise (foley).
    var loudness: Double?

    static func == (a: Settings, b: Settings) -> Bool {
      a.highPass == b.highPass && a.noiseRangeDB == b.noiseRangeDB && a.gateRangeDB == b.gateRangeDB
        && a.deEss == b.deEss && a.eq?.low == b.eq?.low && a.eq?.presence == b.eq?.presence
        && a.eq?.air == b.eq?.air && a.compressor == b.compressor && a.loudness == b.loudness
    }
  }

  static func settings(for preset: Preset) -> Settings {
    switch preset {
    case .podcast:
      Settings(highPass: 80, noiseRangeDB: 12, gateRangeDB: 10, deEss: 0.5, eq: (-2.5, 2.5, 2), compressor: (-20, 3), loudness: -16)
    case .natural:
      Settings(highPass: 60, noiseRangeDB: 7, gateRangeDB: nil, deEss: 0.3, eq: (-1, 1, 1), compressor: (-18, 2), loudness: -16)
    case .radio:
      Settings(highPass: 100, noiseRangeDB: 12, gateRangeDB: 14, deEss: 0.65, eq: (-3, 3.5, 2.5), compressor: (-22, 4), loudness: -14)
    case .clean:
      Settings(highPass: 40, noiseRangeDB: 12, gateRangeDB: 18, deEss: nil, eq: nil, compressor: (-18, 2), loudness: nil)
    case .tight:
      Settings(highPass: 80, noiseRangeDB: 15, gateRangeDB: 30, deEss: nil, eq: nil, compressor: (-24, 4), loudness: nil)
    case .raw:
      Settings(highPass: 20, noiseRangeDB: 0, gateRangeDB: nil, deEss: nil, eq: nil, compressor: (0, 1), loudness: nil)
    }
  }

  struct Result: Sendable {
    var samples: [Float]
    /// The take's own loudness before the chain (LUFS), and the room's (dBFS RMS).
    var inputLoudness: Double?
    var room: Double?
  }

  /// Run the chain. `noise` is where only the room is heard (seconds into `x`).
  static func process(
    _ x: [Float],
    preset: Preset,
    disabled: Set<Step> = [],
    noise: ClosedRange<Double>? = nil
  ) -> Result {
    let input = loudness(x)
    let room = roomLevel(x, noise: noise)
    let on = { (step: Step) in Step.steps(for: preset.kind).contains(step) && !disabled.contains(step) }
    let s = settings(for: preset)
    var y = x
    guard !y.isEmpty else { return Result(samples: y, inputLoudness: input, room: room) }

    if on(.highPass) {
      var hp = TakeFilter.highPass(s.highPass, q: 0.707)
      var hp2 = TakeFilter.highPass(s.highPass, q: 0.707)
      y = y.map { hp2.run(hp.run($0)) }
    }
    if on(.noise), s.noiseRangeDB > 0, let room {
      // A soft expander: below the room's level + 6 dB the take dips, up to the
      // preset's range, so the hiss between words goes but nothing is cut.
      y = expand(y, threshold: room + 6, ratio: 2, range: s.noiseRangeDB, attack: 0.005, release: 0.12)
    }
    if on(.gate), let range = s.gateRangeDB, let room {
      y = expand(y, threshold: room + 14, ratio: 8, range: range, attack: 0.002, release: 0.18, hold: 0.12)
    }
    if on(.deEss), let amount = s.deEss {
      y = deEss(y, amount: amount)
    }
    if on(.eq), let eq = s.eq {
      var low = TakeFilter.peak(300, q: 1.1, gain: eq.low)
      var presence = TakeFilter.peak(3_600, q: 1.2, gain: eq.presence)
      var air = TakeFilter.highShelf(10_000, gain: eq.air)
      y = y.map { air.run(presence.run(low.run($0))) }
    }
    if on(.compressor), s.compressor.ratio > 1 {
      y = compress(y, threshold: s.compressor.threshold, ratio: s.compressor.ratio, attack: 0.006, release: 0.14)
    }
    if on(.loudness) {
      if let target = s.loudness, let measured = loudness(y) {
        y = gain(y, db: target - measured)
        y = limit(y, ceiling: -1.5)
      } else {
        y = normalisePeak(y, to: -1)
      }
    } else {
      y = limit(y, ceiling: -0.3)
    }
    return Result(samples: y, inputLoudness: input, room: room)
  }

  // MARK: - Measuring

  /// Integrated loudness (ITU-R BS.1770: K-weighting, 400 ms blocks with 75 %
  /// overlap, absolute gate at -70 LUFS and relative gate 10 LU under), mono.
  static func loudness(_ x: [Float]) -> Double? {
    var shelf = TakeFilter.highShelf(1_500, gain: 4, q: 0.707)
    var hp = TakeFilter.highPass(38, q: 0.5)
    let k = x.map { hp.run(shelf.run($0)) }
    let block = Int(0.4 * rate), step = block / 4
    guard k.count >= block else {
      let ms = k.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, k.count))
      return ms > 0 ? -0.691 + 10 * log10(ms) : nil
    }
    var powers: [Double] = []
    var i = 0
    while i + block <= k.count {
      var sum = 0.0
      for j in i ..< i + block { sum += Double(k[j] * k[j]) }
      powers.append(sum / Double(block))
      i += step
    }
    let lufs = { (p: Double) in -0.691 + 10 * log10(max(p, 1e-12)) }
    let absolute = powers.filter { lufs($0) > -70 }
    guard !absolute.isEmpty else { return nil }
    let relative = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
    let gated = absolute.filter { lufs($0) > relative }
    guard !gated.isEmpty else { return nil }
    return lufs(gated.reduce(0, +) / Double(gated.count))
  }

  /// The room's RMS (dBFS): the countdown's when given, else the quietest
  /// tenth of 20 ms frames.
  static func roomLevel(_ x: [Float], noise: ClosedRange<Double>?) -> Double? {
    let frame = Int(0.02 * rate)
    if let noise {
      let a = max(0, Int(noise.lowerBound * rate)), b = min(x.count, Int(noise.upperBound * rate))
      if b - a >= frame { return rmsDB(x[a ..< b]) }
    }
    guard x.count >= frame * 10 else { return nil }
    var levels: [Double] = []
    var i = 0
    while i + frame <= x.count {
      levels.append(rmsDB(x[i ..< i + frame]))
      i += frame
    }
    levels.sort()
    return levels[levels.count / 10]
  }

  static func rmsDB(_ x: ArraySlice<Float>) -> Double {
    let ms = x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))
    return 10 * log10(max(ms, 1e-12))
  }

  static func peakDB(_ x: [Float]) -> Double {
    20 * log10(max(Double(x.map(abs).max() ?? 0), 1e-9))
  }

  // MARK: - Dynamics

  /// Downward expander: below `threshold` (dBFS RMS) the level drops `ratio`
  /// times faster, never more than `range` dB.
  static func expand(
    _ x: [Float], threshold: Double, ratio: Double, range: Double,
    attack: Double, release: Double, hold: Double = 0
  ) -> [Float] {
    var env = 0.0, gainDB = 0.0, held = 0
    let detector = coefficient(0.01), up = coefficient(attack), down = coefficient(release), holdSamples = Int(hold * rate)
    return x.map { sample in
      env = detector * env + (1 - detector) * Double(sample * sample)
      let level = 10 * log10(max(env, 1e-12))
      var target = 0.0
      if level < threshold {
        target = -min(range, (threshold - level) * (ratio - 1))
        if held > 0 { held -= 1; target = gainDB }
      } else {
        held = holdSamples
      }
      // Opening is fast (attack), closing slow (release).
      gainDB = target > gainDB ? up * gainDB + (1 - up) * target : down * gainDB + (1 - down) * target
      return sample * Float(pow(10, gainDB / 20))
    }
  }

  /// RMS compressor with make-up so the loud parts keep their level.
  static func compress(_ x: [Float], threshold: Double, ratio: Double, attack: Double, release: Double) -> [Float] {
    var env = 0.0, gainDB = 0.0
    let detector = coefficient(0.01), up = coefficient(attack), down = coefficient(release)
    let makeup = (threshold * (1 - 1 / ratio)) * -0.25
    return x.map { sample in
      env = detector * env + (1 - detector) * Double(sample * sample)
      let level = 10 * log10(max(env, 1e-12))
      let target = level > threshold ? (threshold + (level - threshold) / ratio) - level : 0
      gainDB = target < gainDB ? up * gainDB + (1 - up) * target : down * gainDB + (1 - down) * target
      return sample * Float(pow(10, (gainDB + makeup) / 20))
    }
  }

  /// Sibilance (5–9 kHz) louder than the rest is pulled down, only up there.
  static func deEss(_ x: [Float], amount: Double) -> [Float] {
    var split = TakeFilter.highPass(5_000, q: 0.707)
    var band = TakeFilter.bandPass(7_000, q: 1)
    var sEnv = 0.0, fEnv = 0.0, g = 1.0
    let detector = coefficient(0.005), release = coefficient(0.06)
    return x.map { sample in
      let high = split.run(sample)
      let s = band.run(sample)
      sEnv = detector * sEnv + (1 - detector) * Double(s * s)
      fEnv = detector * fEnv + (1 - detector) * Double(sample * sample)
      let excess = 10 * log10(max(sEnv, 1e-12) / max(fEnv, 1e-12)) + 6
      let target = excess > 0 ? pow(10, -min(12, excess * amount) / 20) : 1
      g = target < g ? target : release * g + (1 - release) * target
      return sample - high * Float(1 - g)
    }
  }

  /// A fast peak limiter to `ceiling` dBFS, with a hard clip as the last guard.
  static func limit(_ x: [Float], ceiling: Double) -> [Float] {
    let c = Float(pow(10, ceiling / 20)), release = Float(coefficient(0.05))
    var g: Float = 1
    return x.map { sample in
      let need = abs(sample) * g > c ? c / max(abs(sample), 1e-9) : 1
      g = need < g ? need : release * g + (1 - release) * min(1, need)
      return max(-c, min(c, sample * g))
    }
  }

  static func gain(_ x: [Float], db: Double) -> [Float] {
    let k = Float(pow(10, db / 20))
    return x.map { $0 * k }
  }

  static func normalisePeak(_ x: [Float], to db: Double) -> [Float] {
    let peak = x.map(abs).max() ?? 0
    guard peak > 1e-6 else { return x }
    return gain(x, db: db - 20 * log10(Double(peak)))
  }

  private static func coefficient(_ seconds: Double) -> Double {
    exp(-1 / (max(seconds, 1e-4) * rate))
  }
}

// MARK: - Biquad filter (RBJ cookbook)

nonisolated struct TakeFilter {
  var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
  var z1 = 0.0, z2 = 0.0

  mutating func run(_ x: Float) -> Float {
    let input = Double(x)
    let y = b0 * input + z1
    z1 = b1 * input - a1 * y + z2
    z2 = b2 * input - a2 * y
    return Float(y)
  }

  private static func make(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) -> TakeFilter {
    TakeFilter(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
  }

  private static func w(_ f: Double) -> (cos: Double, sin: Double) {
    let w0 = 2 * .pi * min(f, VideoEditorTakeProcessor.rate * 0.45) / VideoEditorTakeProcessor.rate
    return (cos(w0), sin(w0))
  }

  static func highPass(_ f: Double, q: Double) -> TakeFilter {
    let (c, s) = w(f), alpha = s / (2 * q)
    return make((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
  }

  static func bandPass(_ f: Double, q: Double) -> TakeFilter {
    let (c, s) = w(f), alpha = s / (2 * q)
    return make(alpha, 0, -alpha, 1 + alpha, -2 * c, 1 - alpha)
  }

  static func peak(_ f: Double, q: Double, gain: Double) -> TakeFilter {
    let (c, s) = w(f), alpha = s / (2 * q), a = pow(10, gain / 40)
    return make(1 + alpha * a, -2 * c, 1 - alpha * a, 1 + alpha / a, -2 * c, 1 - alpha / a)
  }

  static func highShelf(_ f: Double, gain: Double, q: Double = 0.707) -> TakeFilter {
    let (c, s) = w(f), a = pow(10, gain / 40), alpha = s / (2 * q), r = 2 * sqrt(a) * alpha
    return make(
      a * ((a + 1) + (a - 1) * c + r), -2 * a * ((a - 1) + (a + 1) * c), a * ((a + 1) + (a - 1) * c - r),
      (a + 1) - (a - 1) * c + r, 2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - r
    )
  }
}
