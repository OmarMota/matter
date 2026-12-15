//
//  DotMatrix.swift
//  Matter
//
//  Matter's dot language: a 5×5 grid of round dots with the corners off,
//  animated one dot at a time. The motions come from the Dot Matrix library
//  (zzzzshawn/matrix): Tri Orbit, Radar Arc, Heart Pulse; plus Matter's own
//  record disc, countdown fill, paste ripple, miss bounce and delete fold.
//
//  Nothing ever cuts from one state to the next: every dot keeps its own
//  brightness and eases toward the new motion, the old and new motions
//  cross-fade, and the colour slides between the two. Hand the view a new
//  motion and colour and it morphs into them.
//

import SwiftUI

enum DotMatrixMotion: Equatable {
  /// The record mark: a bright 3×3 core, a softer rim. Still.
  case disc
  /// Starting: the disc fills dot by dot from the centre, like a countdown.
  case fill
  /// Heart Pulse: a dual beat travelling outward, ring by ring; the voice
  /// level (when given) rides on top of it.
  case heart
  /// Tri Orbit: three heads chase the 12-dot rim, each with a tail.
  case orbit
  /// Radar Arc: an arm sweeps around the centre with a soft wake.
  case radar
  /// Two waves from the centre outward, then a quiet centre dot.
  case ripple
  /// A wave that goes out, finds nothing and comes back, twice; then rests.
  case miss
  /// The dots fold into the centre and go out, the outer ring first.
  case vanish
  /// Paused: two upright bars, still.
  case paused
}

/// The few colours the dots speak in. White is work in progress, green a
/// result, amber needs you, red is only ever recording.
enum DotMatrixInk: Equatable {
  case rec, chalk, ok, warn, quiet

  fileprivate var rgb: SIMD3<Double> {
    switch self {
    case .rec: SIMD3(255, 45, 85) / 255
    case .chalk: SIMD3(244, 248, 233) / 255
    case .ok: SIMD3(52, 199, 89) / 255
    case .warn: SIMD3(255, 179, 64) / 255
    case .quiet: SIMD3(150, 150, 156) / 255
    }
  }
}

/// Keeps the dots' state between frames so a change of motion is a morph,
/// not a cut. One engine per on-screen matrix; keep it in `@State`.
@MainActor
final class DotMatrixEngine {
  /// The voice, 0…1, read every frame (Heart Pulse only).
  var level: () -> Double = { 0 }

  private var motion: DotMatrixMotion = .disc
  private var since: TimeInterval?
  private var previous: (motion: DotMatrixMotion, since: TimeInterval)?
  private var changedAt: TimeInterval = -.infinity
  private var fromInk = DotMatrixInk.rec.rgb
  private var toInk = DotMatrixInk.rec.rgb
  private var inkChangedAt: TimeInterval = -.infinity
  private var dots: [Double]?
  private var lastFrame: TimeInterval?
  private var levels: [(time: TimeInterval, value: Double)] = []

  /// How long the old motion takes to hand over to the new one.
  private static let crossFade: TimeInterval = 0.45
  /// How quickly a dot follows its target: never a jump.
  private static let follow: TimeInterval = 0.07

  /// The motion and colour to morph into; repeating the current ones does
  /// nothing (a one-shot motion is not restarted).
  func show(_ motion: DotMatrixMotion, ink: DotMatrixInk, now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
    if motion != self.motion || since == nil {
      if let since { previous = (self.motion, since) }
      self.motion = motion
      since = now
      changedAt = now
    }
    if ink.rgb != toInk {
      fromInk = currentInk(at: now)
      toInk = ink.rgb
      inkChangedAt = now
    }
  }

  /// The 25 dot opacities (masked corners included, at 0) and the colour at `t`.
  func frame(at t: TimeInterval, reduceMotion: Bool) -> (dots: [Double], ink: SIMD3<Double>) {
    let voice = level()
    levels.append((t, voice))
    if let first = levels.first, t - first.time > 1 { levels.removeFirst(levels.count > 90 ? 30 : 1) }

    var target = targets(motion, since: since ?? t, at: t, reduceMotion: reduceMotion)
    if let previous {
      let k = smooth(min(1, (t - changedAt) / Self.crossFade))
      if k >= 1 {
        self.previous = nil
      } else {
        let old = targets(previous.motion, since: previous.since, at: t, reduceMotion: reduceMotion)
        for i in 0..<25 { target[i] = old[i] + (target[i] - old[i]) * k }
      }
    }

    var current = dots ?? target
    let dt = min(0.1, max(0, t - (lastFrame ?? t)))
    let blend = reduceMotion ? 1 : 1 - exp(-dt / Self.follow)
    for i in 0..<25 { current[i] += (target[i] - current[i]) * blend }
    dots = current
    lastFrame = t
    return (current, currentInk(at: t))
  }

  private func currentInk(at t: TimeInterval) -> SIMD3<Double> {
    let k = smooth(min(1, max(0, (t - inkChangedAt) / Self.crossFade)))
    return fromInk + (toInk - fromInk) * k
  }

  private func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }

  /// The voice as it was `ago` seconds back: each ring outward repeats it later.
  private func voice(ago: TimeInterval, at t: TimeInterval) -> Double {
    let want = t - ago
    return levels.last { $0.time <= want }?.value ?? 0
  }

  // MARK: - Motions

  static func isMasked(_ r: Int, _ c: Int) -> Bool { (r == 0 || r == 4) && (c == 0 || c == 4) }

  private static let ring: [(Int, Int)] = [(0, 1), (0, 2), (0, 3), (1, 4), (2, 4), (3, 4), (4, 3), (4, 2), (4, 1), (3, 0), (2, 0), (1, 0)]
  private static let fillOrder: [(Int, Int)] = [
    (2, 2), (1, 2), (2, 3), (3, 2), (2, 1), (1, 1), (1, 3), (3, 3), (3, 1),
    (0, 1), (0, 2), (0, 3), (1, 4), (2, 4), (3, 4), (4, 3), (4, 2), (4, 1), (3, 0), (2, 0), (1, 0),
  ]

  private func targets(_ motion: DotMatrixMotion, since: TimeInterval, at t: TimeInterval, reduceMotion: Bool) -> [Double] {
    var out = [Double](repeating: 0, count: 25)
    let elapsed = max(0, t - since)
    for r in 0..<5 {
      for c in 0..<5 where !Self.isMasked(r, c) {
        let d = hypot(Double(r - 2), Double(c - 2))
        let value: Double
        if reduceMotion, motion != .disc, motion != .paused {
          value = motion == .vanish ? 0.06 : d < 0.5 ? 0.9 : 0.45
        } else {
          value = opacity(motion, r: r, c: c, d: d, elapsed: elapsed, t: t)
        }
        out[r * 5 + c] = min(1, max(0.06, value))
      }
    }
    return out
  }

  private func opacity(_ motion: DotMatrixMotion, r: Int, c: Int, d: Double, elapsed: Double, t: Double) -> Double {
    switch motion {
    case .disc:
      return (1...3).contains(r) && (1...3).contains(c) ? 1 : 0.5

    case .fill:
      let k = Self.fillOrder.firstIndex { $0 == (r, c) } ?? 0
      return elapsed * 18 > Double(k) ? 0.9 : 0.12

    case .heart:
      let tier = d < 0.5 ? 0 : d < 1.5 ? 1 : 2
      let lag = Double(tier) * 0.13
      // The library's dual-beat cadence, always on: it shows the take is running.
      let p = (t - lag).truncatingRemainder(dividingBy: 1.4) / 1.4
      let beat = min(1, (max(0, sin(p * .pi * 2)) + max(0, sin(p * .pi * 4)) * 0.55) * 0.7)
      let voice = voice(ago: lag, at: t)
      let level = max(beat * (voice > 0.08 ? 0.35 : 1), voice)
      let base = [0.32, 0.1, 0.05][tier], gain = [0.68, 0.85, 0.75][tier]
      return base + level * gain

    case .orbit:
      guard let i = Self.ring.firstIndex(where: { $0 == (r, c) }) else { return d < 0.5 ? 0.2 : 0.07 }
      let step = Int((t / 1.2) * 12) % 12
      var best = 0.1
      for h in 0..<3 {
        let head = (step + h * 4) % 12
        let behind = (head - i + 12) % 12
        if behind < 4 { best = max(best, [1, 0.55, 0.28, 0.12][behind]) }
      }
      return best

    case .radar:
      let y = Double(r - 2), x = Double(c - 2)
      if d < 0.5 { return 0.62 }
      let th = (t.truncatingRemainder(dividingBy: 1.8) / 1.8) * .pi * 2
      let sx = cos(th), sy = sin(th)
      if x * sx + y * sy > 0.3, abs(x * sy - y * sx) < 0.55 { return 0.96 }
      // The wake: a little behind the arm.
      let bx = cos(th - 0.5), by = sin(th - 0.5)
      if x * bx + y * by > 0.3, abs(x * by - y * bx) < 0.6 { return 0.42 }
      return d > 1.6 && d < 2.3 ? 0.22 : 0.08

    case .ripple:
      if elapsed > 1.6 { return d < 0.5 ? 0.5 : 0.1 }
      var v = 0.08
      for delay in [0, 0.38] {
        let front = (elapsed - delay) * 4.2
        guard front > -0.6, front < 3.6 else { continue }
        v = max(v, exp(-pow(d - front, 2) / 0.35))
      }
      return v

    case .miss:
      if elapsed > 1.7 { return d < 0.5 ? 0.9 : d < 1.5 ? 0.25 : 0.08 }
      let k = elapsed.truncatingRemainder(dividingBy: 0.8) / 0.8
      let front = (k < 0.5 ? k * 2 : (1 - k) * 2) * 2.3
      return max(0.08, exp(-pow(d - front, 2) / 0.3))

    case .vanish:
      return 0.85 - elapsed * 2.2 * (d + 0.7) / 2.2

    case .paused:
      return (c == 1 || c == 3) && (1...3).contains(r) ? 0.9 : 0.08
    }
  }
}

/// Draws an engine's dots at the display's frame rate.
struct DotMatrixView: View {
  let engine: DotMatrixEngine
  var motion: DotMatrixMotion
  var ink: DotMatrixInk
  var size: CGFloat = 20

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation) { timeline in
      let frame = engine.frame(at: timeline.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
      Canvas { context, canvasSize in
        let pitch = canvasSize.width / 5
        let radius = pitch * 0.34
        let color = Color(red: frame.ink.x, green: frame.ink.y, blue: frame.ink.z)
        for r in 0..<5 {
          for c in 0..<5 where !DotMatrixEngine.isMasked(r, c) {
            let rect = CGRect(
              x: (CGFloat(c) + 0.5) * pitch - radius, y: (CGFloat(r) + 0.5) * pitch - radius,
              width: radius * 2, height: radius * 2
            )
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(frame.dots[r * 5 + c])))
          }
        }
      }
    }
    .frame(width: size, height: size)
    .onAppear { engine.show(motion, ink: ink) }
    .onChange(of: motion) { _, new in engine.show(new, ink: ink) }
    .onChange(of: ink) { _, new in engine.show(motion, ink: new) }
    .accessibilityHidden(true)
  }
}
