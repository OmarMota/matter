//
//  VideoEditorMainView.swift
//  Matter
//
//  The editor, laid out as Video Producer's studio editor (they are one family):
//  a dark room with rounded panels 10 pt apart — the picture in its box with the
//  side column of cards beside it (the selection, Record, the Audio Producer),
//  the transport, and the timeline with its track heads on the left — and every
//  output choice in one bar at the bottom. Bold sans labels, mono for times and
//  values, orange for the selection. The rail and sidebars on the left keep the
//  background and zoom settings.
//

import AVFoundation
import SwiftUI

/// Main view for video editor containing player, timeline, controls, and output
struct VideoEditorMainView: View {
  @ObservedObject var state: VideoEditorState
  var primaryActionTitle: String = "Convert"
  var onSave: (() -> Void)?
  var onCancel: (() -> Void)?
  var onOpenInVideoProducer: (() -> Void)?

  /// The timeline's height, set by the divider above it and kept across windows.
  @AppStorage("videoEditor.studioTimelineHeight") private var timelineHeight: Double = 400
  @State private var dividerDragStart: Double?

  /// The room around the panels and between them: the studio's 16 and 10 pt.
  static let gutter: CGFloat = 16
  static let gap: CGFloat = 10

  static let minimumTimelineHeight: CGFloat = 110
  static let minimumPreviewHeight: CGFloat = 280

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

      if state.isGIF {
        gifContent
      } else {
        videoEditorContent
      }

      VideoEditorBottomBar(
        state: state,
        primaryActionTitle: primaryActionTitle,
        onCancel: { onCancel?() },
        onConvert: { onSave?() },
        onOpenInVideoProducer: onOpenInVideoProducer
      )
    }
    .background(EditorRoomBackground())
    .environment(\.colorScheme, .dark)
    // Native sliders, toggles and pickers take the editor's orange, not the system accent.
    .tint(EditorBrand.selection)
    .accentColor(EditorBrand.selection)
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
    GeometryReader { geometry in
      let height = Self.clampedTimelineHeight(timelineHeight, in: geometry.size.height)
      VStack(spacing: 0) {
        videoWorkspaceRow
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        VideoControlsView(state: state)

        timelineDivider(containerHeight: geometry.size.height)

        // Keep this GeometryReader responsive to parent/window width changes;
        // equatable-wrapping the container can freeze its initial viewport size.
        VideoTimelineView(state: state, availableHeight: height - 2)
          .frame(height: height - 2, alignment: .top)
          .clipShape(Radius.rect(Radius.card))
          .editorPanel()
          .padding(.horizontal, Self.gutter)
          .overlay(alignment: .bottom) {
            // The selected sounds' actions, over the bottom of the timeline.
            VideoEditorSoundSelectionToolbar(state: state)
              .padding(.bottom, 12)
          }
          .padding(.bottom, Self.gap)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// The divider between the picture and the timeline: drag it to give one
  /// more room. Pulled down, the timeline's rows shrink, then it scrolls.
  private func timelineDivider(containerHeight: CGFloat) -> some View {
    ZStack {
      Color.clear
      Rectangle().fill(EditorBrand.ink(dividerDragStart == nil ? 0.25 : 0.6)).frame(width: 36, height: 2)
    }
    .frame(height: 8)
    .contentShape(Rectangle())
    .onHover { inside in
      if inside { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
    }
    .gesture(
      DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          let start = dividerDragStart ?? Double(Self.clampedTimelineHeight(timelineHeight, in: containerHeight))
          if dividerDragStart == nil { dividerDragStart = start }
          timelineHeight = Double(Self.clampedTimelineHeight(start - Double(value.translation.height), in: containerHeight))
        }
        .onEnded { _ in dividerDragStart = nil }
    )
    .help(L10n.VideoProject.timelineDividerHint)
  }

  static func clampedTimelineHeight(_ height: Double, in containerHeight: CGFloat) -> CGFloat {
    let maximum = max(minimumTimelineHeight, containerHeight - minimumPreviewHeight)
    return min(maximum, max(minimumTimelineHeight, CGFloat(height)))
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

      if showsSideColumn {
        VideoEditorSideColumn(state: state)
          .padding(.top, Self.gap)
          .padding(.trailing, Self.gutter)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: state.isLeftSidebarVisible)
    .animation(.easeInOut(duration: 0.2), value: state.leftSidebarPanel)
  }

  /// The side column belongs to a video project (its sounds and recording).
  private var showsSideColumn: Bool {
    !state.isGIF && (state.project != nil || !state.soundClips.isEmpty)
  }

  private var showsCropBar: Bool {
    state.exportSettings.dimensionPreset == .crop && !state.exportSettings.format.isAudioOnly
  }

  private var videoPlayerColumn: some View {
    VStack(spacing: Self.gap) {
      // The picture's box, as the studio's stage: rounded, a hairline, near black.
      ZoomableVideoPlayerSection(state: state)
        .frame(minHeight: 140)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
        .background(EditorBrand.screen, in: Radius.rect(Radius.card))
        .overlay(Radius.rect(Radius.card).strokeBorder(EditorBrand.hairline, lineWidth: 1))

      if showsCropBar {
        VideoEditorCropBar(state: state)
      }
    }
    .padding(.leading, Self.gutter)
    .padding(.trailing, showsSideColumn ? Self.gap : Self.gutter)
    .padding(.top, Self.gap)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}
