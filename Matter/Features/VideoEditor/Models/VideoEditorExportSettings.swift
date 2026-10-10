//
//  VideoEditorExportSettings.swift
//  Matter
//
//  Export configuration models for video editor
//

import AVFoundation
import Foundation

nonisolated enum VideoEditorExportLayout {
  private static let minimumEvenDimension = 2

  static func evenSize(_ size: CGSize) -> CGSize {
    CGSize(
      width: CGFloat(evenDimension(for: size.width)),
      height: CGFloat(evenDimension(for: size.height))
    )
  }

  static func aspectRatioCanvasSize(for naturalSize: CGSize, aspectRatio: CGSize) -> CGSize {
    guard naturalSize.width > 0,
          naturalSize.height > 0,
          aspectRatio.width > 0,
          aspectRatio.height > 0
    else {
      return .zero
    }

    let naturalShortEdge = min(naturalSize.width, naturalSize.height)
    let ratioShortEdge = min(aspectRatio.width, aspectRatio.height)
    let scale = naturalShortEdge / ratioShortEdge

    return evenSize(
      CGSize(
        width: aspectRatio.width * scale,
        height: aspectRatio.height * scale
      )
    )
  }

  static func aspectFitRect(sourceSize: CGSize, in canvasSize: CGSize) -> CGRect {
    guard sourceSize.width > 0,
          sourceSize.height > 0,
          canvasSize.width > 0,
          canvasSize.height > 0
    else {
      return CGRect(origin: .zero, size: canvasSize)
    }

    let scale = min(canvasSize.width / sourceSize.width, canvasSize.height / sourceSize.height)
    let fittedSize = CGSize(
      width: sourceSize.width * scale,
      height: sourceSize.height * scale
    )

    return CGRect(
      x: (canvasSize.width - fittedSize.width) / 2,
      y: (canvasSize.height - fittedSize.height) / 2,
      width: fittedSize.width,
      height: fittedSize.height
    )
  }

  static func aspectRatioString(for size: CGSize) -> String? {
    let width = Int(size.width.rounded())
    let height = Int(size.height.rounded())
    guard width > 0, height > 0 else { return nil }

    let divisor = gcd(width, height)
    guard divisor > 0 else { return nil }

    return "\(width / divisor):\(height / divisor)"
  }

  /// Smallest crop side, in source pixels.
  static let minimumCropSide: CGFloat = 64

  /// A crop rect held inside the source frame and at least `minimumCropSide` a side.
  static func clampedCrop(_ rect: CGRect, in naturalSize: CGSize) -> CGRect {
    guard naturalSize.width > 0, naturalSize.height > 0 else { return .zero }
    let minimumWidth = min(minimumCropSide, naturalSize.width)
    let minimumHeight = min(minimumCropSide, naturalSize.height)
    let width = max(minimumWidth, min(rect.width.isFinite ? rect.width : naturalSize.width, naturalSize.width))
    let height = max(minimumHeight, min(rect.height.isFinite ? rect.height : naturalSize.height, naturalSize.height))
    let x = max(0, min(rect.minX.isFinite ? rect.minX : 0, naturalSize.width - width))
    let y = max(0, min(rect.minY.isFinite ? rect.minY : 0, naturalSize.height - height))
    return CGRect(x: x, y: y, width: width, height: height)
  }

  /// The largest crop of `aspect` (width / height) that fits the source, centred on
  /// `current`'s centre and kept inside the frame.
  static func largestCrop(aspect: CGFloat, centredOn current: CGRect, in naturalSize: CGSize) -> CGRect {
    guard aspect > 0, naturalSize.width > 0, naturalSize.height > 0 else { return current }
    let width = min(naturalSize.width, naturalSize.height * aspect)
    let height = width / aspect
    return clampedCrop(
      CGRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height),
      in: naturalSize
    )
  }

  private static func evenDimension(for value: CGFloat) -> Int {
    let rounded = max(Int(value.rounded()), minimumEvenDimension)
    let evenValue = rounded - (rounded % 2)
    return max(evenValue, minimumEvenDimension)
  }

  private static func gcd(_ a: Int, _ b: Int) -> Int {
    var x = abs(a)
    var y = abs(b)

    while y != 0 {
      let remainder = x % y
      x = y
      y = remainder
    }

    return max(x, 1)
  }
}

// MARK: - Export Quality

nonisolated enum ExportQuality: String, CaseIterable, Identifiable, Codable {
  case low = "Low"
  case medium = "Medium"
  case high = "High"

  var id: String {
    rawValue
  }

  var localizedLabel: String {
    switch self {
    case .low: L10n.Common.low
    case .medium: L10n.Common.medium
    case .high: L10n.Common.high
    }
  }

  /// Maps to AVAssetExportSession preset
  var exportPreset: String {
    switch self {
    case .low: AVAssetExportPresetMediumQuality
    case .medium: AVAssetExportPresetHighestQuality
    case .high: AVAssetExportPresetHighestQuality
    }
  }

  /// Bitrate multiplier for file size estimation
  var bitrateMultiplier: Float {
    switch self {
    case .low: 0.3
    case .medium: 0.6
    case .high: 1.0
    }
  }
}

// MARK: - Export Format

/// Output container and codec. `original` keeps the source's container (the old
/// behaviour); the rest convert. MP3 is not offered: AVFoundation has no MP3 encoder
/// and the app ships no LAME/FFmpeg, so audio-only exports are AAC in M4A.
/// `gif` renders the edit to a silent MP4 first and turns that into an animated GIF
/// (`VideoEditorGIFOutput`); like audio only, it never replaces the original.
nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Codable {
  case original = "Original"
  case mp4H264 = "MP4 H.264"
  case mp4HEVC = "MP4 HEVC"
  case movH264 = "MOV H.264"
  case audioM4A = "M4A"
  case gif = "GIF"

  var id: String {
    rawValue
  }

  var localizedLabel: String {
    switch self {
    case .original: L10n.VideoEditor.formatOriginal
    case .mp4H264: "MP4 · H.264"
    case .mp4HEVC: "MP4 · HEVC"
    case .movH264: "MOV · H.264"
    case .audioM4A: L10n.VideoEditor.formatAudioOnlyM4A
    case .gif: "GIF"
    }
  }

  var icon: String {
    switch self {
    case .original: "doc"
    case .mp4H264, .movH264: "film"
    case .mp4HEVC: "film.stack"
    case .audioM4A: "waveform"
    case .gif: "photo.stack"
    }
  }

  /// Drops the picture and writes the (trimmed, mixed, speed-scaled) audio only.
  var isAudioOnly: Bool {
    self == .audioM4A
  }

  /// An animated GIF made from the rendered edit: no sound, a frame rate from Quality.
  var isGIF: Bool {
    self == .gif
  }

  /// Audio only and GIF make a different kind of file, so Save always writes a copy.
  var makesSeparateFile: Bool {
    isAudioOnly || isGIF
  }

  /// Extension of the written file. `original` keeps whatever the source uses.
  func fileExtension(sourceExtension: String) -> String {
    switch self {
    case .original: sourceExtension.lowercased()
    case .mp4H264, .mp4HEVC: "mp4"
    case .movH264: "mov"
    case .audioM4A: "m4a"
    case .gif: "gif"
    }
  }

  func fileType(sourceExtension: String) -> AVFileType {
    switch fileExtension(sourceExtension: sourceExtension) {
    case "mov": .mov
    case "m4v": .m4v
    case "m4a": .m4a
    default: .mp4
    }
  }

  /// HEVC and audio-only need their own presets; the H.264 formats follow the
  /// Quality setting exactly as the source-container export always has.
  func exportPreset(quality: ExportQuality) -> String {
    switch self {
    case .original, .mp4H264, .movH264, .gif: quality.exportPreset
    case .mp4HEVC: AVAssetExportPresetHEVCHighestQuality
    case .audioM4A: AVAssetExportPresetAppleM4A
    }
  }
}

// MARK: - Audio Export Mode

nonisolated enum AudioExportMode: String, CaseIterable, Identifiable, Codable {
  case keep = "Keep Original"
  case mute = "Mute"
  case custom = "Custom Volume"

  var id: String {
    rawValue
  }

  var localizedLabel: String {
    switch self {
    case .keep: L10n.VideoEditor.keepOriginal
    case .mute: L10n.VideoEditor.mute
    case .custom: L10n.VideoEditor.customVolume
    }
  }

  var icon: String {
    switch self {
    case .keep: "speaker.wave.2"
    case .mute: "speaker.slash"
    case .custom: "slider.horizontal.3"
    }
  }
}

// MARK: - Audio Track Roles

nonisolated enum VideoEditorAudioTrackRole: Equatable, Identifiable {
  case mixed
  case systemAudio
  case microphone
  case additional(Int)

  var id: String {
    switch self {
    case .mixed:
      "mixed"
    case .systemAudio:
      "systemAudio"
    case .microphone:
      "microphone"
    case .additional(let index):
      "additional-\(index)"
    }
  }

  var localizedLabel: String {
    switch self {
    case .mixed:
      L10n.VideoEditor.audioVolume
    case .systemAudio:
      L10n.VideoEditor.systemAudio
    case .microphone:
      L10n.VideoEditor.microphoneAudio
    case .additional(let index):
      L10n.VideoEditor.additionalAudioTrack(index)
    }
  }

  var compactLabel: String {
    switch self {
    case .mixed:
      L10n.VideoEditor.audioVolume
    case .systemAudio:
      L10n.VideoEditor.systemAudioShort
    case .microphone:
      L10n.VideoEditor.microphoneAudioShort
    case .additional(let index):
      L10n.VideoEditor.additionalAudioTrackShort(index)
    }
  }

  var icon: String {
    switch self {
    case .mixed:
      "speaker.wave.2"
    case .systemAudio:
      "desktopcomputer"
    case .microphone:
      "mic"
    case .additional:
      "waveform"
    }
  }

  static func roles(forAudioTrackCount count: Int) -> [VideoEditorAudioTrackRole] {
    guard count > 0 else { return [] }
    guard count > 1 else { return [.mixed] }

    return (0 ..< count).map { index in
      switch index {
      case 0:
        .systemAudio
      case 1:
        .microphone
      default:
        .additional(index + 1)
      }
    }
  }
}

enum VideoEditorAudioMixFactory {
  static func makeAudioMix(
    for audioTracks: [AVAssetTrack],
    settings: ExportSettings,
    roles: [VideoEditorAudioTrackRole] = []
  ) -> AVMutableAudioMix? {
    guard settings.audioMode == .custom else { return nil }
    guard !audioTracks.isEmpty else { return nil }

    let resolvedRoles: [VideoEditorAudioTrackRole] = if roles.count == audioTracks.count {
      roles
    } else {
      VideoEditorAudioTrackRole.roles(forAudioTrackCount: audioTracks.count)
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = zip(audioTracks, resolvedRoles).map { audioTrack, role in
      let params = AVMutableAudioMixInputParameters(track: audioTrack)
      params.setVolume(settings.effectiveVolume(for: role), at: .zero)
      return params
    }
    return mix
  }
}

// MARK: - Export Dimensions

nonisolated enum ExportDimensionPreset: String, CaseIterable, Identifiable, Codable {
  case original = "Original"
  case ratio1x1 = "1:1"
  case ratio4x3 = "4:3"
  case ratio3x4 = "3:4"
  case ratio3x2 = "3:2"
  case ratio2x3 = "2:3"
  case ratio16x9 = "16:9"
  case ratio9x16 = "9:16"
  case percent90 = "90%"
  case percent80 = "80%"
  case percent60 = "60%"
  case percent50 = "50%"
  case percent40 = "40%"
  case percent30 = "30%"
  case percent20 = "20%"
  case custom = "Custom"
  /// Scaled so the short side is 720, 1080 or 2160 pixels.
  case p720 = "720p"
  case p1080 = "1080p"
  case p2160 = "4K"
  /// Custom size: the output is a crop of the source picture (`ExportSettings.cropRect`).
  case crop = "Crop"

  var id: String {
    rawValue
  }

  static let aspectRatioPresets: [ExportDimensionPreset] = [
    .ratio1x1,
    .ratio4x3,
    .ratio3x4,
    .ratio3x2,
    .ratio2x3,
    .ratio16x9,
    .ratio9x16,
  ]

  /// Returns scale factor for percentage-based presets
  var scaleFactor: CGFloat? {
    switch self {
    case .percent90: 0.90
    case .percent80: 0.80
    case .percent60: 0.60
    case .percent50: 0.50
    case .percent40: 0.40
    case .percent30: 0.30
    case .percent20: 0.20
    default: nil
    }
  }

  var aspectRatio: CGSize? {
    switch self {
    case .ratio1x1:
      CGSize(width: 1, height: 1)
    case .ratio4x3:
      CGSize(width: 4, height: 3)
    case .ratio3x4:
      CGSize(width: 3, height: 4)
    case .ratio3x2:
      CGSize(width: 3, height: 2)
    case .ratio2x3:
      CGSize(width: 2, height: 3)
    case .ratio16x9:
      CGSize(width: 16, height: 9)
    case .ratio9x16:
      CGSize(width: 9, height: 16)
    default:
      nil
    }
  }

  var isAspectRatioPreset: Bool {
    aspectRatio != nil
  }

  /// Short side of the output for the resolution presets.
  var shortSide: CGFloat? {
    switch self {
    case .p720: 720
    case .p1080: 1080
    case .p2160: 2160
    default: nil
    }
  }

  /// Display label showing dimensions when available
  func displayLabel(for naturalSize: CGSize) -> String {
    // Guard against invalid dimensions (before video loads)
    guard naturalSize.width > 0, naturalSize.height > 0 else {
      return rawValue
    }

    switch self {
    case .original:
      return L10n.VideoEditor.originalDimensionsLabel(
        Int(naturalSize.width),
        Int(naturalSize.height)
      )
    case .ratio1x1, .ratio4x3, .ratio3x4, .ratio3x2, .ratio2x3, .ratio16x9, .ratio9x16:
      guard let aspectRatio else { return rawValue }
      let size = VideoEditorExportLayout.aspectRatioCanvasSize(
        for: naturalSize,
        aspectRatio: aspectRatio
      )
      return "\(rawValue) (\(Int(size.width))×\(Int(size.height)))"
    case .percent90, .percent80, .percent60, .percent50, .percent40, .percent30, .percent20:
      guard let scale = scaleFactor else { return rawValue }
      let size = VideoEditorExportLayout.evenSize(
        CGSize(
          width: naturalSize.width * scale,
          height: naturalSize.height * scale
        )
      )
      return "\(rawValue) (\(Int(size.width))×\(Int(size.height)))"
    case .custom, .crop:
      return L10n.Common.custom
    case .p720, .p1080, .p2160:
      return rawValue
    }
  }
}

// MARK: - Export Settings Container

nonisolated struct ExportSettings: Equatable, Codable {
  static let minimumAudioVolume: Float = 0
  static let maximumAudioVolume: Float = 2

  var format: ExportFormat = .original
  var quality: ExportQuality = .high
  var dimensionPreset: ExportDimensionPreset = .original
  var customWidth: Int = 1920
  var customHeight: Int = 1080
  var aspectRatioLocked: Bool = true
  var audioMode: AudioExportMode = .keep
  var audioVolume: Float = 1.0 // Mixed/fallback track, 0.0 to 2.0 (0% to 200%)
  var systemAudioVolume: Float = 1.0 // First Matter recording audio track
  var microphoneAudioVolume: Float = 1.0 // Second Matter recording audio track
  /// Custom size: the part of the source picture to keep, in source pixels (origin
  /// top-left). Applies while `dimensionPreset == .crop`; nil keeps the whole frame.
  var cropRect: CGRect?
  /// The resolution (short side: 720, 1080, 2160) of a ratio canvas
  /// (`dimensionPreset` 1:1, 16:9…); nil keeps the recording's own scale. The
  /// ratio and the size are chosen apart: the background's Ratio sets the
  /// canvas' shape, the bottom bar's Size how many pixels it has.
  var ratioShortSide: Int?

  /// The crop the export applies, or nil when there is none (another size preset,
  /// no rect, or a rect covering the whole frame).
  func effectiveCropRect(for naturalSize: CGSize) -> CGRect? {
    guard dimensionPreset == .crop, let cropRect,
          naturalSize.width > 0, naturalSize.height > 0
    else { return nil }
    let clamped = VideoEditorExportLayout.clampedCrop(cropRect, in: naturalSize)
    let isWholeFrame = clamped.minX < 0.5 && clamped.minY < 0.5
      && abs(clamped.width - naturalSize.width) < 0.5 && abs(clamped.height - naturalSize.height) < 0.5
    return isWholeFrame ? nil : clamped
  }

  /// Compute actual export dimensions for VIDEO CONTENT ONLY
  /// Note: Background padding is applied separately during rendering
  func exportSize(from naturalSize: CGSize) -> CGSize {
    switch dimensionPreset {
    case .original:
      return naturalSize

    case .ratio1x1, .ratio4x3, .ratio3x4, .ratio3x2, .ratio2x3, .ratio16x9, .ratio9x16:
      guard let aspectRatio = dimensionPreset.aspectRatio else {
        return naturalSize
      }
      let canvas = VideoEditorExportLayout.aspectRatioCanvasSize(
        for: naturalSize,
        aspectRatio: aspectRatio
      )
      let short = min(canvas.width, canvas.height)
      guard let target = ratioShortSide, target > 0, short > 0 else { return canvas }
      let scale = CGFloat(target) / short
      return VideoEditorExportLayout.evenSize(
        CGSize(width: canvas.width * scale, height: canvas.height * scale)
      )

    case .percent90, .percent80, .percent60, .percent50, .percent40, .percent30, .percent20:
      guard let scale = dimensionPreset.scaleFactor else {
        return naturalSize
      }
      return VideoEditorExportLayout.evenSize(
        CGSize(
          width: naturalSize.width * scale,
          height: naturalSize.height * scale
        )
      )

    case .custom:
      return VideoEditorExportLayout.evenSize(
        CGSize(width: customWidth, height: customHeight)
      )

    case .p720, .p1080, .p2160:
      let short = min(naturalSize.width, naturalSize.height)
      guard let target = dimensionPreset.shortSide, short > 0 else { return naturalSize }
      let scale = target / short
      return VideoEditorExportLayout.evenSize(
        CGSize(width: naturalSize.width * scale, height: naturalSize.height * scale)
      )

    case .crop:
      // H.264/HEVC need even sides; the crop rounds down to the nearest even pixel.
      let crop = effectiveCropRect(for: naturalSize)?.size ?? naturalSize
      return VideoEditorExportLayout.evenSize(crop)
    }
  }

  func videoContentRect(from naturalSize: CGSize) -> CGRect {
    VideoEditorExportLayout.aspectFitRect(
      sourceSize: effectiveCropRect(for: naturalSize)?.size ?? naturalSize,
      in: exportSize(from: naturalSize)
    )
  }

  func aspectRatioString(from naturalSize: CGSize) -> String? {
    VideoEditorExportLayout.aspectRatioString(for: exportSize(from: naturalSize))
  }

  /// Check if audio should be included in export
  var shouldIncludeAudio: Bool {
    audioMode != .mute
  }

  /// Get effective volume (0.0 to 2.0)
  var effectiveVolume: Float {
    effectiveVolume(for: .mixed)
  }

  func audioVolume(for role: VideoEditorAudioTrackRole) -> Float {
    switch role {
    case .mixed, .additional:
      Self.clampedAudioVolume(audioVolume)
    case .systemAudio:
      Self.clampedAudioVolume(systemAudioVolume)
    case .microphone:
      Self.clampedAudioVolume(microphoneAudioVolume)
    }
  }

  func effectiveVolume(for role: VideoEditorAudioTrackRole) -> Float {
    switch audioMode {
    case .keep:
      1.0
    case .mute:
      0.0
    case .custom:
      audioVolume(for: role)
    }
  }

  mutating func setAudioVolume(_ volume: Float, for role: VideoEditorAudioTrackRole) {
    let clampedVolume = Self.clampedAudioVolume(volume)
    switch role {
    case .mixed, .additional:
      audioVolume = clampedVolume
    case .systemAudio:
      systemAudioVolume = clampedVolume
    case .microphone:
      microphoneAudioVolume = clampedVolume
    }
  }

  mutating func muteAllAudioVolumes() {
    audioVolume = 0
    systemAudioVolume = 0
    microphoneAudioVolume = 0
  }

  mutating func resetMutedAudioVolumesToDefault() {
    if audioVolume == 0 {
      audioVolume = 1.0
    }
    if systemAudioVolume == 0 {
      systemAudioVolume = 1.0
    }
    if microphoneAudioVolume == 0 {
      microphoneAudioVolume = 1.0
    }
  }

  private static func clampedAudioVolume(_ volume: Float) -> Float {
    min(max(volume, minimumAudioVolume), maximumAudioVolume)
  }
}

// Recipes saved before a field existed must still decode, so every key is optional
// and falls back to its default. Kept in an extension to preserve the memberwise init.
extension ExportSettings {
  private enum CodingKeys: String, CodingKey {
    case format, quality, dimensionPreset, customWidth, customHeight, aspectRatioLocked
    case audioMode, audioVolume, systemAudioVolume, microphoneAudioVolume
    case cropRect, ratioShortSide
  }

  nonisolated init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: CodingKeys.self)
    format = try container.decodeIfPresent(ExportFormat.self, forKey: .format) ?? format
    quality = try container.decodeIfPresent(ExportQuality.self, forKey: .quality) ?? quality
    dimensionPreset = try container.decodeIfPresent(ExportDimensionPreset.self, forKey: .dimensionPreset)
      ?? dimensionPreset
    customWidth = try container.decodeIfPresent(Int.self, forKey: .customWidth) ?? customWidth
    customHeight = try container.decodeIfPresent(Int.self, forKey: .customHeight) ?? customHeight
    aspectRatioLocked = try container.decodeIfPresent(Bool.self, forKey: .aspectRatioLocked) ?? aspectRatioLocked
    audioMode = try container.decodeIfPresent(AudioExportMode.self, forKey: .audioMode) ?? audioMode
    audioVolume = try container.decodeIfPresent(Float.self, forKey: .audioVolume) ?? audioVolume
    systemAudioVolume = try container.decodeIfPresent(Float.self, forKey: .systemAudioVolume) ?? systemAudioVolume
    microphoneAudioVolume = try container.decodeIfPresent(Float.self, forKey: .microphoneAudioVolume)
      ?? microphoneAudioVolume
    cropRect = try container.decodeIfPresent(CGRect.self, forKey: .cropRect)
    ratioShortSide = try container.decodeIfPresent(Int.self, forKey: .ratioShortSide)
  }
}
