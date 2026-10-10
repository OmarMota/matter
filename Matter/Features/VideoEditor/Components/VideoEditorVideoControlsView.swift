//
//  VideoEditorVideoControlsView.swift
//  Matter
//
//  The transport under the picture, as frosted panels (studio-timeline mockup):
//  PLAY with the frame and 5 s steps, a progress line to scrub and the time;
//  then history, add and Delete; then the two timeline tools (Select, Cut)
//  and the safe-area guides. The zoom lives on the timeline's ruler.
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
  /// The row's buttons: compact, so the picture and the timeline get the room.
  static let buttonSize: CGFloat = 28

  init(state: VideoEditorState) {
    _state = ObservedObject(wrappedValue: state)
    _playbackState = ObservedObject(wrappedValue: state.playbackState)
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
  }

  var body: some View {
    HStack(spacing: 8) {
      transport
        .frame(maxWidth: .infinity)
        .editorPanel()

      history
        .editorPanel()

      if !state.isGIF {
        tools
          .editorPanel()
      }
    }
    .frame(height: 44)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  // MARK: - Playback

  private var transport: some View {
    HStack(spacing: 14) {
      Button {
        state.togglePlayback()
      } label: {
        HStack(spacing: 10) {
          Image(systemName: playbackState.isPlaying ? "stop.fill" : "play.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(playbackState.isPlaying ? EditorBrand.selection : EditorBrand.chalk)
          Text(playbackState.isPlaying ? L10n.VideoProject.pauseShort : L10n.VideoProject.playShort)
            .font(EditorBrand.mono(13).weight(.medium))
            .tracking(1.4)
            .textCase(.uppercase)
            .lineLimit(1)
        }
        .foregroundStyle(EditorBrand.chalk)
        .frame(minWidth: 84, alignment: .leading)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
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
    }
    .padding(.leading, 16)
    .padding(.trailing, 16)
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
      .buttonStyle(EditorMonoButtonStyle(height: 44))
      .disabled(!state.canDeleteSelection || state.isGIF)
      .help(L10n.VideoEditor.deleteSelectionHint)
    }
    .padding(.leading, 8)
    .frame(maxHeight: .infinity)
  }

  // MARK: - Tools and guides

  private var tools: some View {
    HStack(spacing: 0) {
      tool(.select, title: L10n.VideoEditor.selectTool, help: L10n.VideoEditor.selectToolHint)
      tool(.cut, title: L10n.VideoEditor.cutTool, help: L10n.VideoEditor.cutToolHint)
      Rectangle().fill(EditorBrand.hairline).frame(width: 1).padding(.vertical, 8)
      // Title/Action Safe guides (and the layers menu beside it).
      VideoEditorGuidesControl()
        .padding(.horizontal, 8)
    }
    .frame(maxHeight: .infinity)
  }

  /// Their keys (V, C) are listed in the side column's Keys.
  private func tool(_ tool: VideoEditorTimelineTool, title: String, help: String) -> some View {
    Button {
      state.timelineTool = tool
    } label: {
      Text(title)
    }
    .buttonStyle(EditorMonoButtonStyle(isOn: state.timelineTool == tool, height: 44))
    .help(help)
  }

  private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 12, weight: .medium))
    }
    .buttonStyle(EditorIconButtonStyle(size: Self.buttonSize, isBordered: false))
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

/// The transport's progress: a hairline to click or drag along, the elapsed
/// part in chalk, and the time over the length in mono.
private struct VideoEditorTransportProgress: View {
  let state: VideoEditorState
  @ObservedObject var playbackState: VideoEditorPlaybackState
  /// Passed in so the length updates once the video has loaded.
  let duration: Double

  var body: some View {
    let duration = max(0.0001, duration)
    let now = CMTimeGetSeconds(playbackState.currentTime)
    HStack(spacing: 14) {
      GeometryReader { geometry in
        let width = geometry.size.width
        ZStack(alignment: .leading) {
          Rectangle().fill(EditorBrand.ink(0.2)).frame(height: 1)
          Rectangle().fill(EditorBrand.chalk)
            .frame(width: width * CGFloat(max(0, min(now / duration, 1))), height: 2)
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
          .foregroundStyle(EditorBrand.chalk)
        Text("/ " + EditorBrand.clockTenths(duration))
          .foregroundStyle(EditorBrand.ink40)
      }
      .font(EditorBrand.mono(13))
      .monospacedDigit()
      .lineLimit(1)
      .fixedSize()
    }
  }
}
