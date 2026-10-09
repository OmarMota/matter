//
//  VideoEditorMainView.swift
//  Matter
//
//  The editor, rebuilt around the timeline (brand/editor.html): a big picture, one
//  row of controls under it, the timeline with its lanes, and every output choice
//  in one bar at the bottom. Black and chalk, hard edges. The rail and sidebars on
//  the left keep the background and zoom settings.
//

import AVFoundation
import SwiftUI

/// Main view for video editor containing player, timeline, controls, and output
struct VideoEditorMainView: View {
  @ObservedObject var state: VideoEditorState
  var primaryActionTitle: String = "Convert"
  var onSave: (() -> Void)?
  var onCancel: (() -> Void)?

  /// Computed property for current frame preview
  private var currentFrameImage: NSImage? {
    guard !state.frameThumbnails.isEmpty else { return nil }
    let duration = CMTimeGetSeconds(state.duration)
    guard duration > 0 else { return nil }
    let progress = (state.sourceContext(atSequence: CMTimeGetSeconds(state.currentTime))?.sourceTime
      ?? CMTimeGetSeconds(state.currentTime)) / duration
    // Thumbnails are sampled at the center of each cell of the source
    // (VideoEditorState.generateFrameThumbnails), so the slot holding the frame
    // under the playhead is Int(progress * count).
    let index = Int(progress * Double(state.frameThumbnails.count))
    let clampedIndex = max(0, min(index, state.frameThumbnails.count - 1))
    return state.frameThumbnails[clampedIndex]
  }

  var body: some View {
    VStack(spacing: 0) {
      VideoEditorToolbarView(state: state)

      Rectangle().fill(EditorBrand.hairline).frame(height: 1)

      if state.isGIF {
        gifContent
      } else {
        videoEditorContent
      }

      VideoEditorBottomBar(
        state: state,
        primaryActionTitle: primaryActionTitle,
        onCancel: { onCancel?() },
        onConvert: { onSave?() }
      )
    }
    .background(EditorBrand.black)
    .environment(\.colorScheme, .dark)
    // Keyboard shortcuts. The single timeline keys (V, C, S, ⌫, ← →) go through
    // the window (`VideoEditorWindow.onEditorKey`) so text fields keep them.
    .background {
      if !state.isGIF {
        // Add zoom at playhead (Z key)
        Button("") {
          let currentTime = CMTimeGetSeconds(state.currentTime)
          state.addZoom(at: currentTime)
        }
        .keyboardShortcut("z", modifiers: [])
        .opacity(0)
        .frame(width: 0, height: 0)

        // Set trim start at playhead (I key)
        Button("") {
          state.setTrimStart(state.currentTime)
        }
        .keyboardShortcut("i", modifiers: [])
        .opacity(0)
        .frame(width: 0, height: 0)

        // Set trim end at playhead (O key)
        Button("") {
          state.setTrimEnd(state.currentTime)
        }
        .keyboardShortcut("o", modifiers: [])
        .opacity(0)
        .frame(width: 0, height: 0)

        // Timeline zoom in (⌘= / ⌘+)
        Button("") {
          state.timelineViewport.zoomIn(anchorTime: CMTimeGetSeconds(state.currentTime))
        }
        .keyboardShortcut("=", modifiers: [.command])
        .opacity(0)
        .frame(width: 0, height: 0)

        // Timeline zoom out (⌘-)
        Button("") {
          state.timelineViewport.zoomOut(anchorTime: CMTimeGetSeconds(state.currentTime))
        }
        .keyboardShortcut("-", modifiers: [.command])
        .opacity(0)
        .frame(width: 0, height: 0)

        // Timeline fit (⌘0)
        Button("") {
          state.timelineViewport.fit()
        }
        .keyboardShortcut("0", modifiers: [.command])
        .opacity(0)
        .frame(width: 0, height: 0)
      }
    }
    .disabled(state.isExporting)
    .overlay {
      // Export progress overlay
      if state.isExporting {
        ExportProgressOverlay(state: state)
          .transition(.opacity.combined(with: .scale(scale: 0.96)))
      }
    }
    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: state.isExporting)
    .sheet(item: $state.soundLibraryRequest) { request in
      VideoEditorSoundLibrarySheet(state: state, request: request)
    }
    .ignoresSafeArea(.all, edges: .top)
    .task {
      await state.loadMetadata()
      await state.extractFrames()
    }
  }

  private var gifContent: some View {
    VStack(spacing: 0) {
      AnimatedGIFView(url: state.sourceURL)
        .frame(minHeight: 200)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)
        .padding(24)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(EditorBrand.black)
  }

  private var videoEditorContent: some View {
    VStack(spacing: 0) {
      videoWorkspaceRow
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      // A project's sounds: master level, Library, and the selection's volume.
      if state.project != nil {
        VideoEditorSoundBar(state: state)
          .overlay(alignment: .top) {
            Rectangle().fill(EditorBrand.hairline).frame(height: 1)
          }
      }

      // Keep this GeometryReader responsive to parent/window width changes;
      // equatable-wrapping the container can freeze its initial viewport size.
      VideoTimelineView(state: state)
        .overlay(alignment: .top) {
          Rectangle().fill(EditorBrand.hairline).frame(height: 1)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var videoWorkspaceRow: some View {
    HStack(spacing: 0) {
      VideoEditorLeftRail(state: state)

      Divider()

      if state.isLeftSidebarVisible {
        VideoEditorLeftSidebar(state: state, previewImage: currentFrameImage)
          .frame(maxHeight: .infinity, alignment: .top)

        Divider()
      }

      videoPlayerColumn
    }
    .animation(.easeInOut(duration: 0.2), value: state.isLeftSidebarVisible)
    .animation(.easeInOut(duration: 0.2), value: state.leftSidebarPanel)
  }

  private var showsCropBar: Bool {
    state.exportSettings.dimensionPreset == .crop && !state.exportSettings.format.isAudioOnly
  }

  private var videoPlayerColumn: some View {
    VStack(spacing: 0) {
      VStack(spacing: 10) {
        ZoomableVideoPlayerSection(state: state)
          .frame(minHeight: 160)
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        if showsCropBar {
          VideoEditorCropBar(state: state)
        }
      }
      .padding(.horizontal, 24)
      .padding(.top, 24)
      .padding(.bottom, 14)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(EditorBrand.black)

      VideoControlsView(state: state)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}
