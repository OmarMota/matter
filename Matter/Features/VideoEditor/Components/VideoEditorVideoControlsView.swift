//
//  VideoEditorVideoControlsView.swift
//  Matter
//
//  The one row of controls under the picture (brand/editor.html): history and
//  delete on the left, playback in the middle around a big chalk play button, and
//  on the right the two timeline tools (Select V, Cut C), the thirds grid over the
//  picture, and the timeline zoom.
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

  init(state: VideoEditorState) {
    _state = ObservedObject(wrappedValue: state)
    _playbackState = ObservedObject(wrappedValue: state.playbackState)
    _viewport = ObservedObject(wrappedValue: state.timelineViewport)
  }

  var body: some View {
    HStack(spacing: 12) {
      leftGroup
        .frame(maxWidth: .infinity, alignment: .leading)

      transport
        .fixedSize()

      rightGroup
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(EditorBrand.black)
    .overlay(alignment: .top) {
      Rectangle().fill(EditorBrand.hairline).frame(height: 1)
    }
  }

  // MARK: - Left: history and delete

  private var leftGroup: some View {
    HStack(spacing: 6) {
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

      iconButton("trash", help: L10n.VideoEditor.deleteSelectionHint) {
        state.deleteSelection()
      }
      .disabled(!state.canDeleteSelection || state.isGIF)

      iconButton("plus.rectangle.on.rectangle", help: L10n.VideoEditor.addClipHint) {
        insertClipsViaPicker()
      }
      .disabled(state.isGIF)
    }
  }

  // MARK: - Centre: playback

  private var transport: some View {
    HStack(spacing: 6) {
      iconButton("backward.fill", help: L10n.VideoEditor.backFiveSecondsHint) {
        state.stepTimeline(by: -Self.jumpSeconds)
      }
      iconButton("backward.frame.fill", help: L10n.VideoEditor.frameBackHint) {
        state.stepTimeline(by: -1 / state.frameRate)
      }

      Button {
        state.togglePlayback()
      } label: {
        Image(systemName: playbackState.isPlaying ? "pause.fill" : "play.fill")
          .font(.system(size: 18, weight: .bold))
      }
      .buttonStyle(EditorPlayButtonStyle())
      .help(playbackState.isPlaying ? L10n.VideoEditor.pauseHint : L10n.VideoEditor.playHint)
      .accessibilityLabel(playbackState.isPlaying ? L10n.VideoEditor.pauseHint : L10n.VideoEditor.playHint)

      iconButton("forward.frame.fill", help: L10n.VideoEditor.frameForwardHint) {
        state.stepTimeline(by: 1 / state.frameRate)
      }
      iconButton("forward.fill", help: L10n.VideoEditor.forwardFiveSecondsHint) {
        state.stepTimeline(by: Self.jumpSeconds)
      }
    }
  }

  // MARK: - Right: tools, grid, zoom

  private var rightGroup: some View {
    HStack(spacing: 6) {
      if !state.isGIF {
        EditorSegmented(
          items: [
            .init(
              option: VideoEditorTimelineTool.select,
              title: L10n.VideoEditor.selectTool,
              icon: "cursorarrow",
              keycap: "V",
              help: L10n.VideoEditor.selectToolHint
            ),
            .init(
              option: VideoEditorTimelineTool.cut,
              title: L10n.VideoEditor.cutTool,
              icon: "scissors",
              keycap: "C",
              help: L10n.VideoEditor.cutToolHint
            ),
          ],
          selection: state.timelineTool,
          height: 38
        ) { tool in
          state.timelineTool = tool
        }
      }

      Button {
        state.isGridVisible.toggle()
      } label: {
        Image(systemName: "grid")
          .font(.system(size: 14, weight: .medium))
      }
      .buttonStyle(EditorIconButtonStyle(isOn: state.isGridVisible))
      .help(L10n.VideoEditor.gridHint)

      if !state.isGIF {
        zoomSlider
      }
    }
  }

  private var zoomSlider: some View {
    HStack(spacing: 8) {
      Text(L10n.VideoEditor.zoomLabel.uppercased())
        .font(EditorBrand.mono(11))
        .foregroundStyle(EditorBrand.ink40)
        .fixedSize()
      Slider(
        value: Binding(
          get: { Double(log(max(1, viewport.zoomLevel))) },
          set: { value in
            viewport.setZoom(CGFloat(exp(value)), anchorTime: CMTimeGetSeconds(playbackState.currentTime))
          }
        ),
        in: 0 ... Double(log(max(1.0001, viewport.effectiveMaxZoom)))
      )
      .controlSize(.mini)
      .tint(EditorBrand.chalk)
      .frame(width: 110)
      .help(L10n.VideoEditorTimeline.zoomIn)
    }
    .padding(.leading, 6)
  }

  private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 14, weight: .medium))
    }
    .buttonStyle(EditorIconButtonStyle())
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
