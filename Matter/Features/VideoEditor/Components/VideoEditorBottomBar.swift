//
//  VideoEditorBottomBar.swift
//  Matter
//
//  The output bar at the bottom of the editor, a panel like the others: Format, Size
//  and Quality side by side, the size it will be in mono with the output pixels and
//  length under it, and the chalk Save pill. Save keeps the Save as Copy / Replace
//  choice behind it. Audio disables size and quality. GIF makes an animated GIF of the
//  edit (Quality is its frame rate) up to `VideoEditorGIFOutput.maximumDuration`; a
//  GIF capture keeps its own format. Anything unavailable says why on hover.
//

import SwiftUI

struct VideoEditorBottomBar: View {
  @ObservedObject var state: VideoEditorState
  var primaryActionTitle: String = L10n.VideoEditor.convert
  var onCancel: () -> Void
  var onConvert: () -> Void
  /// Shown only when a Video Producer folder is linked (Settings › Packages).
  var onOpenInVideoProducer: (() -> Void)? = nil

  /// The four formats in the bar, mapped onto `ExportFormat`.
  enum FormatChoice: Hashable {
    case mp4, mov, gif, audio
  }

  enum SizeChoice: Hashable {
    case original, p720, p1080, p2160, custom

    var preset: ExportDimensionPreset {
      switch self {
      case .original: .original
      case .p720: .p720
      case .p1080: .p1080
      case .p2160: .p2160
      case .custom: .crop
      }
    }

    /// The resolution this choice gives a ratio canvas (nil: its own scale).
    var shortSide: Int? {
      switch self {
      case .p720: 720
      case .p1080: 1080
      case .p2160: 2160
      case .original, .custom: nil
      }
    }
  }

  private var settings: ExportSettings { state.exportSettings }
  private var isAudio: Bool { !state.isGIF && settings.format.isAudioOnly }

  var body: some View {
    HStack(alignment: .bottom, spacing: 14) {
      option(L10n.Common.format) {
        EditorSegmented(items: formatItems, selection: formatSelection) { choose($0) }
          .contextMenu { codecMenu }
      }

      option(L10n.VideoEditor.sizeLabel) {
        EditorSegmented(items: sizeItems, selection: sizeSelection) { choose($0) }
      }

      option(L10n.Common.quality) {
        EditorSegmented(items: qualityItems, selection: isAudio || state.isGIF ? nil : settings.quality) { quality in
          var next = settings
          next.quality = quality
          state.updateExportSettings(next)
        }
      }

      estimate
        .padding(.leading, 4)
        .padding(.bottom, 2)

      Spacer(minLength: 0)

      Button(L10n.Common.cancel, action: onCancel)
        .buttonStyle(EditorRowButtonStyle())

      if let onOpenInVideoProducer, VideoProducerLocation.url != nil {
        // The full name when the bar has room, the short one in a narrow window.
        ViewThatFits(in: .horizontal) {
          videoProducerButton(L10n.VideoEditor.openInVideoProducer, action: onOpenInVideoProducer)
          videoProducerButton(L10n.VideoEditor.openInVideoProducerShort, action: onOpenInVideoProducer)
        }
      }

      Button(action: onConvert) {
        HStack(spacing: 10) {
          Text(primaryActionTitle)
          KeyCaps(combo: KeyCombo(["⌘", "S"]), size: 9.5, color: EditorBrand.chalkInk)
        }
      }
      .buttonStyle(EditorSlabButtonStyle())
      .keyboardShortcut("s", modifiers: [.command])
      .help(L10n.VideoEditor.saveHint)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .editorPanel()
    .padding(.horizontal, VideoEditorMainView.gutter)
    .padding(.bottom, VideoEditorMainView.gutter)
  }

  /// Orange: the edit goes to Video Producer to be commented on. A video only.
  private func videoProducerButton(_ title: String, action: @escaping () -> Void) -> some View {
    let needsVideo = isAudio || state.isMakingGIF || state.isGIF
    return Button(title, action: action)
      .buttonStyle(EditorSlabButtonStyle(fill: EditorBrand.selection, ink: .white))
      .disabled(needsVideo || state.isExporting)
      .help(needsVideo ? L10n.VideoEditor.openInVideoProducerNeedsVideoHint : L10n.VideoEditor.openInVideoProducerHint)
  }

  private func option<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      EditorCaption(text: title)
        .padding(.leading, 4)
      content()
    }
  }

  // MARK: - Format

  private var formatItems: [EditorSegmented<FormatChoice>.Item] {
    [
      .init(option: .mp4, title: "MP4", isEnabled: !state.isGIF),
      .init(option: .mov, title: "MOV", isEnabled: !state.isGIF),
      .init(option: .gif, title: "GIF", isEnabled: isGIFEnabled, help: gifHelp),
      .init(option: .audio, title: L10n.Common.audio, isEnabled: !state.isGIF),
    ]
  }

  private var isGIFEnabled: Bool {
    state.isGIF || state.gifUnavailability == nil
  }

  /// Why GIF is off (and what to do), or what it makes when it is on.
  private var gifHelp: String? {
    if state.isGIF { return nil }
    if let reason = state.gifUnavailability { return reason.message }
    return L10n.VideoEditor.gifFormatHint(Int(VideoEditorGIFOutput.maximumDuration))
  }

  /// What the written file will be, `original` resolved against the source.
  private var formatSelection: FormatChoice {
    if state.isGIF { return .gif }
    switch settings.format {
    case .gif: return .gif
    case .audioM4A: return .audio
    case .movH264: return .mov
    case .mp4H264, .mp4HEVC: return .mp4
    case .original:
      return settings.format.fileExtension(sourceExtension: state.fileExtension) == "mov" ? .mov : .mp4
    }
  }

  private func choose(_ choice: FormatChoice) {
    guard !state.isGIF, choice != formatSelection else { return }
    var next = settings
    switch choice {
    case .mp4: next.format = .mp4H264
    case .mov: next.format = .movH264
    case .audio: next.format = .audioM4A
    case .gif: next.format = .gif
    }
    state.updateExportSettings(next)
  }

  /// Right-click on FORMAT: the codec inside MP4.
  @ViewBuilder
  private var codecMenu: some View {
    if !state.isGIF {
      Button {
        var next = settings
        next.format = .mp4H264
        state.updateExportSettings(next)
      } label: {
        if settings.format == .mp4H264 { Image(systemName: "checkmark") }
        Text(ExportFormat.mp4H264.localizedLabel)
      }
      Button {
        var next = settings
        next.format = .mp4HEVC
        state.updateExportSettings(next)
      } label: {
        if settings.format == .mp4HEVC { Image(systemName: "checkmark") }
        Text(ExportFormat.mp4HEVC.localizedLabel)
      }
    }
  }

  // MARK: - Size

  private var sizeItems: [EditorSegmented<SizeChoice>.Item] {
    let enabled = !isAudio
    let help = isAudio ? L10n.VideoEditor.audioHasNoPictureHint : nil
    return [
      .init(option: .original, title: L10n.VideoEditor.sizeOriginal, isEnabled: enabled, help: help),
      .init(option: .p720, title: "720p", isEnabled: enabled, help: help),
      .init(option: .p1080, title: "1080p", isEnabled: enabled, help: help),
      .init(option: .p2160, title: "4K", isEnabled: enabled, help: help),
      .init(
        option: .custom,
        title: L10n.Common.custom,
        isEnabled: enabled && !state.isGIF,
        help: help ?? L10n.VideoEditor.customSizeHint
      ),
    ]
  }

  private var sizeSelection: SizeChoice? {
    guard !isAudio else { return nil }
    // A ratio from the background panel keeps its shape; Size is its resolution.
    if settings.dimensionPreset.isAspectRatioPreset {
      switch settings.ratioShortSide {
      case 720: return .p720
      case 1080: return .p1080
      case 2160: return .p2160
      default: return .original
      }
    }
    switch settings.dimensionPreset {
    case .original: return .original
    case .p720: return .p720
    case .p1080: return .p1080
    case .p2160: return .p2160
    case .crop: return .custom
    default: return nil // a preset from the old settings drawer: honoured, not offered
    }
  }

  private func choose(_ choice: SizeChoice) {
    var next = settings
    if settings.dimensionPreset.isAspectRatioPreset, choice != .custom {
      // Only the resolution changes: the ratio chosen for the background stays.
      next.ratioShortSide = choice.shortSide
    } else {
      next.dimensionPreset = choice.preset
      next.ratioShortSide = nil
    }
    if choice == .custom, next.cropRect == nil {
      next.cropRect = CGRect(origin: .zero, size: state.naturalSize)
    }
    guard next != settings else { return }
    state.updateExportSettings(next)
  }

  // MARK: - Quality

  private var qualityItems: [EditorSegmented<ExportQuality>.Item] {
    let enabled = !isAudio && !state.isGIF
    return [
      .init(option: .high, title: L10n.VideoEditor.qualityBest, isEnabled: enabled, help: frameRateHelp(.high)),
      .init(option: .medium, title: L10n.VideoEditor.qualityBalanced, isEnabled: enabled, help: frameRateHelp(.medium)),
      .init(option: .low, title: L10n.VideoEditor.qualitySmall, isEnabled: enabled, help: frameRateHelp(.low)),
    ]
  }

  /// For a GIF, Quality is the frame rate: say which.
  private func frameRateHelp(_ quality: ExportQuality) -> String? {
    if isAudio { return L10n.VideoEditor.audioHasNoPictureHint }
    guard state.isMakingGIF else { return nil }
    return L10n.VideoEditor.gifFrameRateHint(VideoEditorGIFOutput.framesPerSecond(for: quality))
  }

  // MARK: - Estimate

  private var estimate: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(estimatedSizeText)
        .font(EditorBrand.mono(15).weight(.semibold))
        .foregroundStyle(EditorBrand.ink94)
        .lineLimit(1)
      Text(specText)
        .font(EditorBrand.mono(11))
        .foregroundStyle(EditorBrand.quiet)
        .lineLimit(1)
    }
    .fixedSize()
  }

  private var estimatedSizeText: String {
    guard state.estimatedFileSize > 0 else { return "—" }
    let megabytes = Double(state.estimatedFileSize) / 1_000_000
    return megabytes < 10
      ? String(format: "≈ %.1f MB", max(0.1, megabytes))
      : String(format: "≈ %.0f MB", megabytes)
  }

  /// Output pixels (background padding included) and length.
  private var specText: String {
    let length = state.isGIF ? state.formattedTrimmedDuration : state.formattedOutputDuration
    if isAudio { return "M4A · \(length)" }
    if state.isMakingGIF {
      let gif = VideoEditorGIFOutput.pixelSize(forVideoSize: state.outputCanvasSize)
      guard gif.width > 0, gif.height > 0 else { return length }
      return "GIF · \(Int(gif.width)) × \(Int(gif.height)) · \(length)"
    }
    let size = settings.exportSize(from: state.naturalSize)
    let padding = state.backgroundStyle != .none ? state.backgroundPadding * 2 : 0
    guard size.width > 0, size.height > 0 else { return length }
    return "\(Int(size.width + padding)) × \(Int(size.height + padding)) · \(length)"
  }
}

// MARK: - Preview

#Preview {
  VideoEditorBottomBar(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test-video.mp4")),
    onCancel: {},
    onConvert: {}
  )
  .frame(width: 1100)
  .background(Color.black)
}
