//
//  VideoEditorGIFOutput.swift
//  Matter
//
//  GIF as an output of a video edit. The edit is rendered through the normal export
//  (clips, trims, spaces, crop, zoom, speed, background) to a silent MP4, which
//  `GIFConverter` then turns into the GIF.
//
//  The limit: `GIFConverter` keeps every frame in memory as a decoded 32-bit bitmap
//  until the file is finalised. At the 960 px long side a 16:9 frame is
//  960 × 540 × 4 ≈ 2 MB, so 30 s is ≈ 0.9 GB at 15 fps and ≈ 1.2 GB at 20 fps — about
//  as far as it should go. The file grows the same way (tens of MB for 30 s), and a GIF
//  that long is past where the format is useful; past it, MP4 is the right output.
//

import CoreGraphics
import Foundation

nonisolated enum VideoEditorGIFOutput {
  /// Longest edit (output length, speed applied) that can be saved as a GIF.
  static let maximumDuration: TimeInterval = 30

  /// Longest side of the GIF, in pixels. Matches GIF captures (`GIFConverter.Options`).
  static let maximumLongSide: CGFloat = 960

  /// Why GIF can't be chosen for this edit.
  enum Unavailability: Equatable {
    /// The file has sound but no picture.
    case noVideoTrack
    /// The edit is longer than `maximumDuration`; carries its output length in seconds.
    case tooLong(TimeInterval)

    /// The tooltip and alert text: what's wrong and what to do.
    var message: String {
      switch self {
      case .noVideoTrack:
        L10n.VideoEditor.gifNoVideoHint
      case .tooLong(let duration):
        L10n.VideoEditor.gifTooLongHint(
          Int(VideoEditorGIFOutput.maximumDuration),
          VideoEditorGIFOutput.clock(duration)
        )
      }
    }
  }

  /// Nil when the edit can be a GIF. The limit allows a hair over 30 s so an edit the
  /// timeline shows as 00:30 is never refused.
  static func unavailability(hasVideoTrack: Bool, outputDuration: TimeInterval) -> Unavailability? {
    guard hasVideoTrack else { return .noVideoTrack }
    guard outputDuration < maximumDuration + 1 else { return .tooLong(outputDuration) }
    return nil
  }

  /// `m:ss` (`h:mm:ss` past an hour), rounded down like the editor's timecodes.
  static func clock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds).rounded(.down))
    if total >= 3600 {
      return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
  }

  /// Quality maps to frame rate: Best is smoother, Small is a third of the frames.
  static func framesPerSecond(for quality: ExportQuality) -> Int {
    switch quality {
    case .high: 20
    case .medium: 15
    case .low: 10
    }
  }

  /// The GIF's pixels for a rendered video of `videoSize` (background included): the
  /// same shape, scaled down so the long side is at most `maximumLongSide`, never up.
  static func pixelSize(forVideoSize videoSize: CGSize) -> CGSize {
    guard videoSize.width > 0, videoSize.height > 0 else { return .zero }
    let scale = min(1, maximumLongSide / max(videoSize.width, videoSize.height))
    return CGSize(
      width: max(1, (videoSize.width * scale).rounded(.down)),
      height: max(1, (videoSize.height * scale).rounded(.down))
    )
  }

  /// Converter settings for a rendered video of `videoSize`. `GIFConverter` caps the
  /// width only, so the long-side cap is expressed as the width it leads to.
  static func converterOptions(quality: ExportQuality, videoSize: CGSize) -> GIFConverter.Options {
    var options = GIFConverter.Options()
    options.fps = framesPerSecond(for: quality)
    let size = pixelSize(forVideoSize: videoSize)
    options.maxWidth = size.width > 0 ? size.width : maximumLongSide
    return options
  }

  /// The settings the intermediate video is rendered with: the same picture (size,
  /// crop), at the best video quality, as a silent MP4. Quality is spent on frame rate.
  static func intermediateSettings(from settings: ExportSettings) -> ExportSettings {
    var intermediate = settings
    intermediate.format = .mp4H264
    intermediate.quality = .high
    intermediate.audioMode = .mute
    return intermediate
  }

  /// Rough size: ImageIO writes every frame whole (no frame differencing) with LZW,
  /// which for screen recordings lands near a third of a byte per pixel per frame.
  static let estimatedBytesPerPixel: Double = 0.35

  static func estimatedFileSize(videoSize: CGSize, duration: TimeInterval, quality: ExportQuality) -> Int64 {
    let size = pixelSize(forVideoSize: videoSize)
    guard size.width > 0, duration > 0 else { return 0 }
    let frames = (duration * Double(framesPerSecond(for: quality))).rounded(.up)
    let bytes = Double(size.width * size.height) * frames * estimatedBytesPerPixel
    return Int64(max(bytes, 1024))
  }
}
