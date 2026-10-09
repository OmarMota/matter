//
//  VideoEditorSoundClip.swift
//  Matter
//
//  A sound placed on the editor's Sounds lane: a click, a key, a whoosh, or the
//  music bed of a video project. Each one is a file inside the project, played
//  at its own time with its own volume, and optionally re-made with one of
//  Sound Studio's presets and mix (SoundDSP), exactly as Sound Studio does to a
//  voice take.
//
//  Where a sound sits when the video is cut:
//
//    .source   (sound effects) `start` is a time in the recording. The sound
//              follows its frame: trims, splits, moves and spaces carry it,
//              speed blocks move it (it still plays at 1x). A sound whose frame
//              is trimmed away is silent and hidden until the frame comes back.
//    .output   (music) `start` is a time in the finished video, kept whatever
//              happens to the picture, and the bed is cut at the video's end.
//

import Foundation

nonisolated struct VideoEditorSoundClip: Identifiable, Equatable, Hashable, Codable {
  enum Anchor: String, Codable, Hashable {
    case source
    case output
  }

  /// The recorder's id ("s001"), or a fresh UUID string.
  var id: String
  var name: String
  /// What the recorder says the sound is ("click", "key", "whoosh", "chime",
  /// "music"…). "Apply to all" works per kind.
  var kind: String
  /// Path of the file inside the project directory ("sounds/s001-click.wav").
  var file: String
  /// Seconds on the anchor's axis.
  var start: TimeInterval
  var anchor: Anchor
  /// Length of the original file, seconds. A preset can make the played sound
  /// longer or shorter; the lane reads the rendered length when it has one.
  var duration: TimeInterval
  /// Linear gain, 0…2. 1 plays the file as recorded.
  var volume: Double
  var isMuted: Bool
  /// Nil plays the file as recorded.
  var effect: VideoEditorSoundEffect?
  /// Seconds, used by the music bed.
  var fadeIn: TimeInterval
  var fadeOut: TimeInterval
  /// Music only: dip under the sound effects (and, optionally, the video's own
  /// audio). On by default.
  var ducking: VideoEditorDucking

  static let volumeRange: ClosedRange<Double> = 0 ... 2
  static let maxFade: TimeInterval = 10

  init(
    id: String = UUID().uuidString,
    name: String,
    kind: String,
    file: String,
    start: TimeInterval,
    anchor: Anchor = .source,
    duration: TimeInterval,
    volume: Double = 1,
    isMuted: Bool = false,
    effect: VideoEditorSoundEffect? = nil,
    fadeIn: TimeInterval = 0,
    fadeOut: TimeInterval = 0,
    ducking: VideoEditorDucking = .default
  ) {
    self.id = id
    self.name = name
    self.kind = kind
    self.file = file
    self.start = max(0, start)
    self.anchor = anchor
    self.duration = max(0, duration)
    self.volume = min(Self.volumeRange.upperBound, max(Self.volumeRange.lowerBound, volume))
    self.isMuted = isMuted
    self.effect = effect
    self.fadeIn = min(Self.maxFade, max(0, fadeIn))
    self.fadeOut = min(Self.maxFade, max(0, fadeOut))
    self.ducking = ducking.clamped
  }

  var isMusic: Bool {
    anchor == .output
  }

  /// The gain the mixer can apply (AVAudioMix stops at 1); anything above is
  /// baked into the rendered file.
  var mixVolume: Float {
    isMuted ? 0 : Float(min(1, max(0, volume)))
  }

  /// Gain baked into the rendered file, ≥ 1.
  var boost: Double {
    max(1, volume)
  }

  /// True when the file plays as it is on disk (no preset, no mix, no boost).
  var playsOriginalFile: Bool {
    (effect?.isNeutral ?? true) && boost <= 1.0001
  }

  /// "−6.0 dB", "0.0 dB", "−∞ dB".
  static func decibelLabel(for volume: Double) -> String {
    guard volume > 0.0001 else { return "−∞ dB" }
    let db = 20 * log10(volume)
    let text = String(format: "%+.1f dB", db)
    return text.replacingOccurrences(of: "-", with: "−")
  }
}

extension VideoEditorSoundClip {
  private enum CodingKeys: String, CodingKey {
    case id, name, kind, file, start, anchor, duration, volume, isMuted, effect, fadeIn, fadeOut, ducking
  }

  nonisolated init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      name: try container.decodeIfPresent(String.self, forKey: .name) ?? "Sound",
      kind: try container.decodeIfPresent(String.self, forKey: .kind) ?? "sound",
      file: try container.decode(String.self, forKey: .file),
      start: try container.decodeIfPresent(TimeInterval.self, forKey: .start) ?? 0,
      anchor: try container.decodeIfPresent(Anchor.self, forKey: .anchor) ?? .source,
      duration: try container.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0,
      volume: try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1,
      isMuted: try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false,
      effect: try container.decodeIfPresent(VideoEditorSoundEffect.self, forKey: .effect),
      fadeIn: try container.decodeIfPresent(TimeInterval.self, forKey: .fadeIn) ?? 0,
      fadeOut: try container.decodeIfPresent(TimeInterval.self, forKey: .fadeOut) ?? 0,
      ducking: try container.decodeIfPresent(VideoEditorDucking.self, forKey: .ducking) ?? .default
    )
  }
}

// MARK: - Lane mix

/// The Sounds and Music lanes' own level and mute (their lane headers). The
/// sound effects start 10 dB down: the recorder's clicks peak near -8 dBFS,
/// which on a silent screen recording reads far too loud.
nonisolated struct VideoEditorLaneMix: Equatable, Hashable, Codable {
  var soundsLevel: Double
  var soundsMuted: Bool
  var musicLevel: Double
  var musicMuted: Bool

  static let defaultSoundsLevel = pow(10, -10.0 / 20)

  static let `default` = VideoEditorLaneMix(
    soundsLevel: defaultSoundsLevel, soundsMuted: false, musicLevel: 1, musicMuted: false
  )

  /// What the mixer multiplies the sound effects by.
  var soundsGain: Float {
    soundsMuted ? 0 : Float(min(1, max(0, soundsLevel)))
  }

  var musicGain: Float {
    musicMuted ? 0 : Float(min(1, max(0, musicLevel)))
  }
}

// MARK: - Decibels

nonisolated enum VideoEditorDecibels {
  /// The bottom of a dB slider: at or below it the slider means silence.
  static let floor: Double = -40

  static func decibels(fromLinear linear: Double) -> Double {
    linear <= 0.000_01 ? floor : max(floor, 20 * log10(linear))
  }

  static func linear(fromDecibels decibels: Double) -> Double {
    decibels <= floor + 0.001 ? 0 : pow(10, decibels / 20)
  }
}

// MARK: - Ducking

/// How the music bed dips while something else plays. Times in seconds.
///
/// The dip starts `attack` BEFORE a sound (the mix is offline, so it can look
/// ahead: the music is already down when the click lands), stays down for the
/// sound plus `hold`, and comes back over `release`. Sounds closer together than
/// attack + release share one dip, so a burst of key presses does not pump.
nonisolated struct VideoEditorDucking: Equatable, Hashable, Codable {
  var isEnabled: Bool
  /// Negative dB, -24…-3.
  var depth: Double
  var attack: TimeInterval
  var hold: TimeInterval
  var release: TimeInterval
  /// Also dip under the recording's own audio (voice, system sound).
  var followsVideoAudio: Bool

  static let depthRange: ClosedRange<Double> = -24 ... -3
  static let attackRange: ClosedRange<TimeInterval> = 0.005 ... 0.5
  static let holdRange: ClosedRange<TimeInterval> = 0 ... 1.5
  static let releaseRange: ClosedRange<TimeInterval> = 0.05 ... 2

  static let `default` = VideoEditorDucking(
    isEnabled: true, depth: -8, attack: 0.04, hold: 0.25, release: 0.25, followsVideoAudio: true
  )

  /// Linear gain while ducked.
  var gain: Double {
    pow(10, depth / 20)
  }

  var clamped: VideoEditorDucking {
    var copy = self
    copy.depth = min(Self.depthRange.upperBound, max(Self.depthRange.lowerBound, depth))
    copy.attack = min(Self.attackRange.upperBound, max(Self.attackRange.lowerBound, attack))
    copy.hold = min(Self.holdRange.upperBound, max(Self.holdRange.lowerBound, hold))
    copy.release = min(Self.releaseRange.upperBound, max(Self.releaseRange.lowerBound, release))
    return copy
  }
}

extension VideoEditorDucking {
  private enum CodingKeys: String, CodingKey {
    case isEnabled, depth, attack, hold, release, followsVideoAudio
  }

  nonisolated init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let fallback = Self.default
    self.init(
      isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? fallback.isEnabled,
      depth: try container.decodeIfPresent(Double.self, forKey: .depth) ?? fallback.depth,
      attack: try container.decodeIfPresent(TimeInterval.self, forKey: .attack) ?? fallback.attack,
      hold: try container.decodeIfPresent(TimeInterval.self, forKey: .hold) ?? fallback.hold,
      release: try container.decodeIfPresent(TimeInterval.self, forKey: .release) ?? fallback.release,
      followsVideoAudio: try container.decodeIfPresent(Bool.self, forKey: .followsVideoAudio)
        ?? fallback.followsVideoAudio
    )
  }
}

// MARK: - Effect

/// A Sound Studio treatment of one sound: "original" (the file itself, through
/// the mix) or one of `SoundDSP.Variant`, re-synthesised from the file's shape.
nonisolated struct VideoEditorSoundEffect: Equatable, Hashable, Codable {
  static let original = "original"

  /// "original" or a `SoundDSP.Variant` raw value. A name this build does not
  /// know (a newer Sound Studio preset) falls back to the original file.
  var variant: String
  var mix: VideoEditorSoundMix

  init(variant: String = Self.original, mix: VideoEditorSoundMix = .neutral) {
    self.variant = variant
    self.mix = mix
  }

  var dspVariant: SoundDSP.Variant? {
    SoundDSP.Variant(rawValue: variant)
  }

  var isOriginal: Bool {
    dspVariant == nil
  }

  /// Nothing to render: the original file through a transparent mix.
  var isNeutral: Bool {
    isOriginal && mix.isNeutral(forOriginal: true)
  }

  /// Every choice the lane and the inspector offer, Original first.
  static var choices: [String] {
    [original] + SoundDSP.Variant.allCases.map(\.rawValue)
  }

  static func title(for variant: String) -> String {
    SoundDSP.Variant(rawValue: variant)?.title ?? "Original"
  }

  static func detail(for variant: String) -> String {
    SoundDSP.Variant(rawValue: variant)?.detail ?? "The recorded sound, through the mix"
  }
}

/// `SoundDSP.Mix` as it is saved. Level is not here: the volume slider owns
/// loudness, and a re-made sound peaks where the original did.
nonisolated struct VideoEditorSoundMix: Equatable, Hashable, Codable {
  var pitch: Double       // semitones, -12…12
  var length: Double      // %, 50…200 (re-made presets)
  var brightness: Double  // 0…100
  var body: Double        // dB at 180 Hz, -9…9
  var space: Double       // 0…100
  var punch: Double       // 0…100
  var timbre: Double      // 0…100

  /// Transparent for the original file: brightness fully open, no drive.
  static let neutral = VideoEditorSoundMix(
    pitch: 0, length: 100, brightness: 100, body: 0, space: 0, punch: 0, timbre: 25
  )

  /// Sound Studio's own starting mix, used when a preset is first picked.
  static var studioDefault: VideoEditorSoundMix {
    VideoEditorSoundMix(SoundDSP.Mix())
  }

  init(pitch: Double, length: Double, brightness: Double, body: Double, space: Double, punch: Double, timbre: Double) {
    self.pitch = min(12, max(-12, pitch))
    self.length = min(200, max(50, length))
    self.brightness = min(100, max(0, brightness))
    self.body = min(9, max(-9, body))
    self.space = min(100, max(0, space))
    self.punch = min(100, max(0, punch))
    self.timbre = min(100, max(0, timbre))
  }

  init(_ mix: SoundDSP.Mix) {
    self.init(
      pitch: mix.pitch, length: mix.length, brightness: mix.brightness, body: mix.body,
      space: mix.space, punch: mix.punch, timbre: mix.timbre
    )
  }

  /// The DSP mix, peaking at `level` dBFS.
  func dspMix(level: Double) -> SoundDSP.Mix {
    SoundDSP.Mix(
      pitch: pitch, length: length, brightness: brightness, body: body,
      space: space, punch: punch, level: level, timbre: timbre
    )
  }

  /// Length and timbre only shape re-made presets, so the original ignores them.
  func isNeutral(forOriginal: Bool) -> Bool {
    abs(pitch) < 0.01 && brightness >= 99.99 && abs(body) < 0.1 && space < 0.01 && punch < 0.01
      && (forOriginal || (abs(length - 100) < 0.01))
  }
}

extension VideoEditorSoundMix {
  private enum CodingKeys: String, CodingKey {
    case pitch, length, brightness, body, space, punch, timbre
  }

  nonisolated init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let fallback = Self.neutral
    self.init(
      pitch: try container.decodeIfPresent(Double.self, forKey: .pitch) ?? fallback.pitch,
      length: try container.decodeIfPresent(Double.self, forKey: .length) ?? fallback.length,
      brightness: try container.decodeIfPresent(Double.self, forKey: .brightness) ?? fallback.brightness,
      body: try container.decodeIfPresent(Double.self, forKey: .body) ?? fallback.body,
      space: try container.decodeIfPresent(Double.self, forKey: .space) ?? fallback.space,
      punch: try container.decodeIfPresent(Double.self, forKey: .punch) ?? fallback.punch,
      timbre: try container.decodeIfPresent(Double.self, forKey: .timbre) ?? fallback.timbre
    )
  }
}

// MARK: - Resolved placement

/// One sound as the composition lays it: a file at a time on the OUTPUT axis
/// (after speed), shared by the preview and every export path. Volume and fades
/// are applied by the mix (`VideoEditorSoundComposer.Gain`).
nonisolated struct VideoEditorSoundPlacement: Equatable, Sendable {
  let clipID: String
  let url: URL
  let outputStart: TimeInterval
}
