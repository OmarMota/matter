//
//  VideoEditorBottomBar.swift
//  Matter
//
//  Bottom bar for the video editor: Cancel + primary (Convert / Save) action.
//

import SwiftUI

struct VideoEditorBottomBar: View {
  @ObservedObject var state: VideoEditorState
  var primaryActionTitle: String = L10n.VideoEditor.convert
  var onCancel: () -> Void
  var onConvert: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      Divider()

      HStack(spacing: 12) {
        Button(L10n.Common.cancel, action: onCancel)
          .buttonStyle(.bordered)

        Spacer()

        Button(primaryActionTitle, action: onConvert)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut("s", modifiers: [.command])
      }
      .padding(.horizontal, WindowSpacingConfiguration.default.toolbarHPadding)
      .padding(.vertical, 12)
    }
  }
}

// MARK: - VideoEditorBottomBarButton

struct VideoEditorBottomBarButton: View {
  let icon: String
  let tooltip: String
  let action: () -> Void

  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 14))
        .foregroundColor(.primary)
        .frame(width: 28, height: 28)
        .background(
          RoundedRectangle(cornerRadius: 6)
            .fill(isHovering ? Color.primary.opacity(0.15) : Color.clear)
        )
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .help(tooltip)
  }
}

// MARK: - Preview

#Preview {
  VideoEditorBottomBar(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test-video.mp4")),
    onCancel: {},
    onConvert: {}
  )
  .frame(width: 600)
  .background(Color(NSColor.windowBackgroundColor))
}
