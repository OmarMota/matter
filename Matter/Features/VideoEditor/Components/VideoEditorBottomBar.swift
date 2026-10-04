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

  @State private var expandedSettingsTab: VideoEditorExportSettingsTab?

  var body: some View {
    VStack(spacing: 0) {
      Divider()

      VStack(spacing: 0) {
        // Settings drawer — expands above the pill row. It renders OUTSIDE the row's
        // glass group: a conditional insert inside a `GlassEffectContainer` re-composites
        // the merged glass pass and erases the sibling buttons' labels during the animation.
        // Top gap matches the row's bottom padding so the block is vertically balanced.
        if let settingsTab = expandedSettingsTab {
          VideoEditorExportSettingsDrawer(
            state: state,
            tab: settingsTab,
            onClose: {
              withAnimation(LiquidGlassTokens.settleSpring) {
                expandedSettingsTab = nil
              }
            }
          )
          .padding(.horizontal, WindowSpacingConfiguration.default.toolbarHPadding)
          .padding(.top, 12)
          .transition(
            .opacity
              .combined(with: .move(edge: .bottom))
          )
        }

        HStack(spacing: 12) {
          // Cancel button (left)
          Button(L10n.Common.cancel, action: onCancel)
            .buttonStyle(.liquidGlass(emphasis: .secondary, capsule: true))

          // Export settings pills (Quality / Dimensions / Audio for video,
          // Dimensions / GIF Info for GIF) — each toggles its drawer section.
          VideoEditorExportSettingsBar(state: state, expandedTab: $expandedSettingsTab)

          Spacer()

          // Primary action button (right) - always enabled
          Button(primaryActionTitle, action: onConvert)
            .buttonStyle(.liquidGlass(emphasis: .primary, capsule: true))
            .keyboardShortcut("s", modifiers: [.command])
        }
        .padding(.horizontal, WindowSpacingConfiguration.default.toolbarHPadding)
        .padding(.vertical, 12)
        // One effect container for the row, so the glass is evaluated in a single pass.
        // Stable content only — the drawer stays outside it (see comment above).
        .liquidGlassGroup(spacing: Spacing.sm)
      }
    }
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
