//
//  VideoEditorVideoControlsView.swift
//  Matter
//
//  The transport under the picture, as the studio's: panels of 34 pt rows.
//  Play with the frame and 5 s steps, a progress line to scrub and the time;
//  then history, add and Delete; then the two timeline tools (Select, Cut)
//  and the safe-area guides; last the timeline's zoom.
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct VideoControlsView: View {
  @ObservedObject var state: VideoEditorState
  @ObservedObject private var playbackState: VideoEditorPlaybackState
  @ObservedObject private var viewport: VideoEditorTimelineViewport

  /// The long jump of the outer transport buttons (and ⇧← / ⇧→).
  static let jumpSeconds: Double = 5
  /// The row's buttons: the panels' 34 pt rows.
  static let buttonSize: CGFloat = EditorBrand.rowHeight

  init(state: VideoEditorState) {
    _state = ObservedObject(wrappedValue: state)
    _playbackState = ObservedObject(wrappedValue: state.playbackState)
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
  }

  var body: some View {
    HStack(spacing: 8) {
      transport
        .frame(maxWidth: .infinity)
        .editorRowPanel()

      history
        .editorRowPanel()

      if !state.isGIF {
        tools
          .editorRowPanel()

        // The timeline's zoom: a place of its own, off the ruler.
        VideoEditorTimelineZoomSlider(state: state)
          .editorRowPanel()
      }
    }
    .frame(height: EditorBrand.rowHeight + EditorBrand.panelPadding * 2)
    .padding(.horizontal, VideoEditorMainView.gutter)
    .padding(.top, VideoEditorMainView.gap)
  }

  // MARK: - Playback

  private var transport: some View {
    HStack(spacing: 2) {
      Button {
        state.togglePlayback()
      } label: {
        Image(systemName: playbackState.isPlaying ? "pause.fill" : "play.fill")
          .font(.system(size: 14, weight: .semibold))
      }
      .buttonStyle(EditorPlayButtonStyle())
      .help(playbackState.isPlaying ? L10n.VideoEditor.pauseHint : L10n.VideoEditor.playHint)
      .accessibilityLabel(playbackState.isPlaying ? L10n.VideoEditor.pauseHint : L10n.VideoEditor.playHint)

      HStack(spacing: 2) {
        iconButton("backward.fill", help: L10n.VideoEditor.backFiveSecondsHint) {
          state.stepTimeline(by: -Self.jumpSeconds)
        }
        iconButton("backward.frame.fill", help: L10n.VideoEditor.frameBackHint) {
          state.stepTimeline(by: -1 / state.frameRate)
        }
        iconButton("forward.frame.fill", help: L10n.VideoEditor.frameForwardHint) {
          state.stepTimeline(by: 1 / state.frameRate)
        }
        iconButton("forward.fill", help: L10n.VideoEditor.forwardFiveSecondsHint) {
          state.stepTimeline(by: Self.jumpSeconds)
        }
      }

      VideoEditorTransportProgress(
        state: state,
        playbackState: playbackState,
        duration: CMTimeGetSeconds(state.timelineDuration)
      )
      .padding(.horizontal, 8)
    }
  }

  // MARK: - History, delete, add

  private var history: some View {
    HStack(spacing: 2) {
      iconButton("arrow.uturn.backward", help: L10n.VideoEditor.undoShortcutHint) {
        state.undo()
      }
      .disabled(!state.canUndo)
      .keyboardShortcut("z", modifiers: [.command])

      iconButton("arrow.uturn.forward", help: L10n.VideoEditor.redoShortcutHint) {
        state.redo()
      }
      .disabled(!state.canRedo)
      .keyboardShortcut("z", modifiers: [.command, .shift])

      iconButton("plus.rectangle.on.rectangle", help: L10n.VideoEditor.addClipHint) {
        insertClipsViaPicker()
      }
      .disabled(state.isGIF)

      // Destructive actions are always named, never an icon alone.
      Button {
        state.deleteSelection()
      } label: {
        Text(L10n.Common.delete)
      }
      .buttonStyle(EditorRowButtonStyle())
      .disabled(!state.canDeleteSelection || state.isGIF)
      .help(L10n.VideoEditor.deleteSelectionHint)
    }
  }

  // MARK: - Tools and guides

  private var tools: some View {
    HStack(spacing: 2) {
      tool(.select, title: L10n.VideoEditor.selectTool, help: L10n.VideoEditor.selectToolHint)
      tool(.cut, title: L10n.VideoEditor.cutTool, help: L10n.VideoEditor.cutToolHint)
      Rectangle().fill(EditorBrand.hairline).frame(width: 1).padding(.vertical, 7).padding(.horizontal, 3)
      // Title/Action Safe guides (and the layers menu beside it).
      VideoEditorGuidesControl()
        .padding(.trailing, 4)
    }
  }

  /// Their keys (V, C) are listed in the side column's Keys.
  private func tool(_ tool: VideoEditorTimelineTool, title: String, help: String) -> some View {
    Button {
      state.timelineTool = tool
    } label: {
      Text(title)
    }
    .buttonStyle(EditorRowButtonStyle(isOn: state.timelineTool == tool))
    .help(help)
  }

  private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 13, weight: .medium))
    }
    .buttonStyle(EditorIconButtonStyle(size: Self.buttonSize))
    .help(help)
    .accessibilityLabel(help)
  }

  private func insertClipsViaPicker() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = ["mov", "mp4", "m4v"].compactMap { UTType(filenameExtension: $0) }
    panel.message = L10n.VideoEditor.addClipPickerMessage
    guard panel.runModal() == .OK else { return }
    // Insert at the playhead, keeping the picker's order for a multi-file selection.
    Task { @MainActor in
      var index = state.insertionIndexAtPlayhead
      for url in panel.urls {
        if await state.insertClip(url: url, at: index) != nil {
          index += 1
        }
      }
    }
  }
}

/// The transport's progress, the studio's compact scrubber: a thin rounded track
/// to click or drag along, the elapsed part and a round knob in chalk, and the
/// time over the length in mono, the length quieter.
private struct VideoEditorTransportProgress: View {
  let state: VideoEditorState
  @ObservedObject var playbackState: VideoEditorPlaybackState
  /// Passed in so the length updates once the video has loaded.
  let duration: Double

  private static let knob: CGFloat = 14

  var body: some View {
    let duration = max(0.0001, duration)
    let now = CMTimeGetSeconds(playbackState.currentTime)
    HStack(spacing: 16) {
      GeometryReader { geometry in
        let width = geometry.size.width
        let x = (width - Self.knob) * CGFloat(max(0, min(now / duration, 1)))
        ZStack(alignment: .leading) {
          Capsule().fill(EditorBrand.ink(0.12)).frame(height: 4)
          Capsule().fill(EditorBrand.chalk).frame(width: x + Self.knob / 2, height: 4)
          Circle().fill(EditorBrand.chalk).frame(width: Self.knob, height: Self.knob).offset(x: x)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              if !playbackState.isScrubbing { state.startScrubbing() }
              let progress = max(0, min(value.location.x / max(width, 1), 1))
              state.scrub(to: CMTime(seconds: Double(progress) * duration, preferredTimescale: 600))
            }
            .onEnded { _ in state.endScrubbing() }
        )
      }
      .frame(minWidth: 60)

      HStack(spacing: 6) {
        Text(EditorBrand.clockTenths(now))
          .foregroundStyle(EditorBrand.ink94)
        Text("/ " + EditorBrand.clockTenths(duration))
          .foregroundStyle(EditorBrand.quiet)
      }
      .font(EditorBrand.mono(14))
      .monospacedDigit()
      .lineLimit(1)
      .fixedSize()
    }
  }
}
