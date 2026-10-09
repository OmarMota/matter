import AVFoundation
import Foundation

/// One immutable authoring recipe for the entire export, including async asset loads.
/// Source camera paths are resolved for this recipe before the exporter consumes it.
@MainActor
struct VideoEditorExportSnapshot {
  let sourceURL: URL
  let asset: AVAsset
  let fileExtension: String
  let duration: CMTime
  let naturalSize: CGSize
  let trimStart: CMTime
  let trimEnd: CMTime
  let trimmedDuration: CMTime
  let clips: [TimelineClip]
  let zoomSegments: [ZoomSegment]
  let speedSegments: [SpeedSegment]
  let recordingMetadata: RecordingMetadata?
  /// Settable so a GIF export can render its silent intermediate from the same recipe.
  var exportSettings: ExportSettings
  let audioTrackRoles: [VideoEditorAudioTrackRole]
  let zoomTransitionDuration: TimeInterval
  let backgroundStyle: BackgroundStyle
  let backgroundPadding: CGFloat
  let backgroundCornerRadius: CGFloat
  let placements: [TimelineSequence.Placement]
  let sequenceMap: TimelineSequenceMap
  private let clipAssets: [UUID: AVAsset]
  /// Sounds at their output times, with the files their settings render to.
  let soundPlacements: [VideoEditorSoundPlacement]
  let soundGains: [String: VideoEditorSoundComposer.Gain]
  var autoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:]

  init(state: VideoEditorState) {
    sourceURL = state.sourceURL
    asset = state.asset
    fileExtension = state.fileExtension
    duration = state.duration
    naturalSize = state.naturalSize
    trimStart = state.trimStart
    trimEnd = state.trimEnd
    trimmedDuration = state.trimmedDuration
    clips = state.clips
    zoomSegments = state.zoomSegments
    speedSegments = state.speedSegments
    recordingMetadata = state.recordingMetadata
    exportSettings = state.exportSettings
    audioTrackRoles = state.audioTrackRoles
    zoomTransitionDuration = state.zoomTransitionDuration
    backgroundStyle = state.backgroundStyle
    backgroundPadding = state.backgroundPadding
    backgroundCornerRadius = state.backgroundCornerRadius
    placements = TimelineSequence.layout(clips)
    sequenceMap = TimelineSequenceMap(clips: clips, speedSegments: speedSegments)
    clipAssets = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, state.clipAsset(for: $0)) })
    soundPlacements = state.soundPlacements()
    soundGains = state.soundGains
  }

  var sequenceDuration: TimeInterval { sequenceMap.sequenceDuration }
  var hasSpeedSegments: Bool { speedSegments.contains { $0.isEnabled && $0.rate != 1 } }
  var hasInsertedClips: Bool { clips.contains { !$0.isPrimary } }
  /// Space between pieces (or before the first) renders as black and silence.
  var hasGaps: Bool { !TimelineSequence.gaps(in: placements).isEmpty }
  var hasSequenceEdits: Bool { clips.count > 1 || hasInsertedClips || hasGaps }
  /// Sounds only exist in a composition, so they force the composition path.
  var hasSoundClips: Bool { !soundPlacements.isEmpty }
  /// A custom crop of the source picture (source pixels), when one is set.
  var cropRect: CGRect? { exportSettings.effectiveCropRect(for: naturalSize) }

  /// What the export writes: the chosen format resolved against the source container.
  var outputFileExtension: String { exportSettings.format.fileExtension(sourceExtension: fileExtension) }
  var outputFileType: AVFileType { exportSettings.format.fileType(sourceExtension: fileExtension) }
  var exportPreset: String { exportSettings.format.exportPreset(quality: exportSettings.quality) }

  func clipAsset(for clip: TimelineClip) -> AVAsset {
    // All assets are captured before any await; never ask the changing editor again.
    clipAssets[clip.id] ?? asset
  }

  func autoFocusPath(for segment: ZoomSegment) -> [AutoFocusCameraSample] {
    autoFocusPaths[segment.id] ?? []
  }
}
