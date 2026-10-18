//
//  VideoEditorToolbarView.swift
//  Matter
//
//  Top toolbar for video editor, as the studio's header: where you are on the
//  left (sidebar, Finder, info, then the title in bold), the actions on the right
//  (REC with its orange dot).
//

import SwiftUI

/// Top toolbar for video editor window
struct VideoEditorToolbarView: View {
  @ObservedObject var state: VideoEditorState

  @State private var editingFilename: String = ""
  @State private var renameError: String?
  @FocusState private var isFilenameFieldFocused: Bool

  var body: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      leftSection
        .fixedSize(horizontal: true, vertical: false)
      centerSection
        .layoutPriority(-1)
      Spacer(minLength: WindowSpacingConfiguration.default.toolbarItemSpacing)
      rightSection
        .fixedSize(horizontal: true, vertical: false)
    }
    .windowToolbarPadding()
    .liquidGlassGroup(spacing: Spacing.xs)
  }

  // MARK: - Left Section

  private var leftSection: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      // A video's undo and redo live in the controls row under the picture; a GIF
      // has no controls row, so they stay up here.
      if state.isGIF {
        undoRedoGroup

        ToolbarDivider()
      }

      if !state.isGIF {
        leftSidebarToggleButton

        ToolbarDivider()
      }

      fileActionsGroup
    }
    .padding(.leading, trafficLightsInsetWidth)
  }

  private var undoRedoGroup: some View {
    HStack(spacing: 4) {
      ToolbarButton(icon: "arrow.uturn.backward", isSelected: false) {
        state.undo()
      }
      .disabled(!state.canUndo)
      .keyboardShortcut("z", modifiers: [.command])
      .help(L10n.VideoEditor.undoShortcutHint)

      ToolbarButton(icon: "arrow.uturn.forward", isSelected: false) {
        state.redo()
      }
      .disabled(!state.canRedo)
      .keyboardShortcut("z", modifiers: [.command, .shift])
      .help(L10n.VideoEditor.redoShortcutHint)
    }
  }

  private var fileActionsGroup: some View {
    HStack(spacing: 4) {
      ToolbarButton(icon: "folder", isSelected: false) {
        state.openInFinder()
      }
      .help(L10n.Common.openInFinder)

      ToolbarButton(
        icon: "info.circle",
        selectedIcon: "info.circle.fill",
        isSelected: state.isVideoInfoSidebarVisible,
        activeGlassTint: ZoomColors.primary
      ) {
        state.toggleVideoInfoSidebar()
      }
      .keyboardShortcut("i", modifiers: [])
      .help(state.isVideoInfoSidebarVisible ? L10n.VideoEditor.hideVideoInfoHint : L10n.VideoEditor.showVideoInfoHint)
      .popover(isPresented: $state.isVideoInfoSidebarVisible, arrowEdge: .bottom) {
        VideoDetailsSidebarView(state: state)
          .frame(width: 320)
          .frame(height: 380)
      }
    }
  }

  private var leftSidebarToggleButton: some View {
    ToolbarButton(
      icon: "sidebar.left",
      isSelected: state.isLeftSidebarVisible,
      activeGlassTint: ZoomColors.primary
    ) {
      state.toggleLeftSidebar()
    }
    .keyboardShortcut("b", modifiers: [.command])
    .help(state.isLeftSidebarVisible ? L10n.VideoEditor.hideLeftSidebarHint : L10n.VideoEditor.showLeftSidebarHint)
  }

  // MARK: - Center Section

  private var centerSection: some View {
    HStack(spacing: 6) {
      if state.isRenamingFile {
        TextField(L10n.VideoEditor.filenamePlaceholder, text: $editingFilename, onCommit: commitRename)
          .textFieldStyle(.plain)
          .font(.system(size: 13, weight: .medium))
          .frame(width: 200)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .liquidGlassChrome(
            shape: Radius.controlRect(forHeight: 24),
            isVisible: true,
            isActive: true
          )
          .focused($isFilenameFieldFocused)
          .onAppear {
            editingFilename = filenameWithoutExtension
            isFilenameFieldFocused = true
          }
          .onExitCommand(perform: cancelRename)
      } else {
        Text(state.displayTitle)
          .font(EditorBrand.label(14))
          .foregroundStyle(EditorBrand.ink94)
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.leading, 4)

        // A project's video is Matter's own copy: its title is the project's.
        if state.project == nil {
          ToolbarButton(
            icon: "pencil",
            isSelected: false
          ) {
            startRename()
          }
          .help(L10n.Common.renameFile)
        }
      }

      if let error = renameError {
        Text(error)
          .font(.system(size: 10))
          .foregroundColor(.red)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .background {
      if state.isRenamingFile {
        Button(action: cancelRename) {
          EmptyView()
        }
        .keyboardShortcut(.cancelAction)
        .opacity(0)
        .frame(width: 0, height: 0)
      }
    }
  }

  // MARK: - Right Section

  // A project's REC: "Rec → Voice" opens Record in the side column; while a
  // take is running it stops it. The section keeps the filename centred.
  private var rightSection: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      if state.project != nil, !state.isGIF {
        recButton
      }
    }
  }

  private var recButton: some View {
    let armed = state.recordTargets.first { $0.id == state.recordTarget }?.label ?? ""
    return Button {
      if state.isRecording {
        state.toggleRecording()
      } else {
        state.isRecordPanelOpen.toggle()
      }
    } label: {
      HStack(spacing: 8) {
        Circle().fill(EditorBrand.selection).frame(width: 8, height: 8)
          .opacity(state.isRecording ? 0.4 : 1)
        Text(state.isRecording ? L10n.VideoProject.stopShort + " · " + armed : L10n.VideoProject.record + " → " + armed)
      }
    }
    .buttonStyle(EditorRowButtonStyle(isOn: state.isRecording || state.isRecordPanelOpen, accent: state.isRecording ? EditorBrand.selection : nil, height: 30))
    .padding(3)
    .editorPanel()
    .help(L10n.VideoProject.recordTitle + " (R)")
  }

  // MARK: - Helpers

  private var trafficLightsInsetWidth: CGFloat {
    let trafficConfig = TrafficLightConfiguration.default
    return trafficConfig.horizontalOffset +
      (3 * 14) +
      (2 * trafficConfig.buttonSpacing) +
      WindowSpacingConfiguration.default.trafficLightsGap
  }

  private var filenameWithoutExtension: String {
    let filename = state.filename
    if let dotIndex = filename.lastIndex(of: ".") {
      return String(filename[..<dotIndex])
    }
    return filename
  }

  private func startRename() {
    editingFilename = filenameWithoutExtension
    renameError = nil
    state.isRenamingFile = true
  }

  private func cancelRename() {
    isFilenameFieldFocused = false
    state.isRenamingFile = false
    renameError = nil
  }

  private func commitRename() {
    do {
      try state.renameFile(to: editingFilename)
      state.isRenamingFile = false
      renameError = nil
    } catch {
      renameError = error.localizedDescription
    }
  }
}

// MARK: - Preview

#Preview {
  VideoEditorToolbarView(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test-video.mov"))
  )
  .frame(width: 800)
  .background(Color(NSColor.windowBackgroundColor))
}
