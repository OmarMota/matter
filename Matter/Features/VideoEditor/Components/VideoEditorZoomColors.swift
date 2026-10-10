//
//  VideoEditorZoomColors.swift
//  Matter
//
//  Interactive zoom block displayed on timeline track
//

import SwiftUI

// MARK: - Zoom Colors

enum ZoomColors {
  /// The editor's one accent: orange, the same as the timeline's selection
  /// (not the system accent, which is whatever the Mac is set to).
  static var primary: Color {
    EditorBrand.selection
  }

  static var primaryDark: Color {
    EditorBrand.selection.opacity(0.85)
  }

  // Semantic colors
  static let disabled = Color(NSColor.disabledControlTextColor)
  static let selected = Color.white
  static let handleHighlight = Color.white.opacity(0.8)

  /// Additional semantic colors for consistency
  static var background: Color {
    Color(NSColor.controlBackgroundColor)
  }

  static var secondaryLabel: Color {
    Color(NSColor.secondaryLabelColor)
  }

  static var tertiaryLabel: Color {
    Color(NSColor.tertiaryLabelColor)
  }
}
