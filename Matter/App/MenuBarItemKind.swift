//
//  MenuBarItemKind.swift
//  Matter
//
//  Stable identifiers for customizable status bar menu entries.
//

import Foundation

/// Logical sections of the status bar menu. Group order is fixed; users reorder
/// items only within a group, and separators render between non-empty groups.
enum MenuBarItemGroup: String, CaseIterable {
  case capture
  case recording
  case tools
}

/// Identifiers for menu entries the user can hide and/or reorder.
/// Raw values are persisted in UserDefaults and TOML config — never rename.
/// Pinned entries (recording status block, permission prompt, What's New,
/// Preferences, Quit) are intentionally not represented here.
enum MenuBarItemKind: String, CaseIterable {
  // Capture
  case captureArea
  case captureAreaAnnotate
  case captureApplication
  case captureFullscreen
  case captureActiveWindow
  case scrollingCapture
  case captureOCR
  case captureSmartElement
  case captureObjectCutout
  case captureDelayed

  // Recording
  case recordScreen
  case recordApplication

  // Tools
  case openAnnotate
  case combineImages
  case editVideo
  case editFile
  case cameraStudio
  case soundStudio
  case videoProducer
  case videoLibrary
  case browserStudio
  case compressPDF
  case openBase
  case openHistory
  case shortcutList

  var group: MenuBarItemGroup? {
    switch self {
    case .captureArea, .captureAreaAnnotate, .captureApplication, .captureFullscreen,
         .captureActiveWindow, .scrollingCapture, .captureOCR, .captureSmartElement,
         .captureObjectCutout, .captureDelayed:
      return .capture
    case .recordScreen, .recordApplication:
      return .recording
    case .openAnnotate, .combineImages, .editVideo, .editFile, .cameraStudio, .soundStudio, .videoProducer, .videoLibrary, .compressPDF, .openBase, .openHistory, .shortcutList:
      return .tools
    case .browserStudio:
      return nil
    }
  }

  /// Taken out of the menus (Browser Studio, 2026-11: unused; videos are
  /// recorded with scripts). matter://studio still opens it.
  var isRetired: Bool { self == .browserStudio }

  /// Items the user can both hide and reorder within their group.
  var isCustomizable: Bool { group != nil }

  /// Items the user can hide but not move from their default position.
  var isHideableOnly: Bool { false }

  /// Title shown in the settings list. Reuses the same L10n keys as the menu.
  var settingsTitle: String {
    switch self {
    case .captureArea: return L10n.Actions.captureArea
    case .captureAreaAnnotate: return L10n.Actions.captureAreaAnnotate
    case .captureApplication: return L10n.PreferencesShortcuts.applicationCaptureTitle
    case .captureFullscreen: return L10n.Actions.captureFullscreen
    case .captureActiveWindow: return L10n.Actions.captureActiveWindow
    case .scrollingCapture: return L10n.Actions.scrollingCapture
    case .captureOCR: return L10n.Actions.captureTextOCR
    case .captureSmartElement: return L10n.Actions.captureSmartElement
    case .captureObjectCutout: return GlobalShortcutKind.objectCutout.displayName
    case .captureDelayed: return L10n.Actions.captureDelayed
    case .recordScreen: return L10n.Menu.recordScreen
    case .recordApplication: return L10n.PreferencesShortcuts.applicationRecordingTitle
    case .openAnnotate: return L10n.Actions.openAnnotate
    case .combineImages: return L10n.Combine.open
    case .editVideo: return L10n.Menu.editVideo
    case .editFile: return "Edit a File…"
    case .browserStudio: return "Browser Studio…"
    case .cameraStudio: return "Camera Studio…"
    case .soundStudio: return "Sound Studio…"
    case .videoProducer: return "Video Producer…"
    case .videoLibrary: return "Video Library…"
    case .compressPDF: return "Compress…"
    case .openBase: return "Open Matter"
    case .openHistory: return L10n.Actions.openHistory
    case .shortcutList: return L10n.Menu.keyboardShortcuts
    }
  }

  /// SF Symbol matching the icon used by the menu entry.
  var systemImage: String {
    switch self {
    case .captureArea: return "crop"
    case .captureAreaAnnotate: return "pencil.and.scribble"
    case .captureApplication: return "macwindow"
    case .captureFullscreen: return "rectangle.dashed"
    case .captureActiveWindow: return "macwindow.on.rectangle"
    case .scrollingCapture: return "arrow.up.and.down"
    case .captureOCR: return "text.viewfinder"
    case .captureSmartElement: return "dot.viewfinder"
    case .captureObjectCutout: return "person.crop.rectangle"
    case .captureDelayed: return "timer"
    case .recordScreen: return "record.circle"
    case .recordApplication: return "square.on.square"
    case .openAnnotate: return "pencil.and.outline"
    case .combineImages: return "rectangle.3.group"
    case .editVideo: return "film"
    case .editFile: return "square.and.pencil"
    case .browserStudio: return "play.rectangle"
    case .cameraStudio: return "video"
    case .soundStudio: return "waveform"
    case .videoProducer: return "film.stack"
    case .videoLibrary: return "square.grid.2x2.fill"
    case .compressPDF: return "doc.zipper"
    case .openBase: return "square.grid.2x2"
    case .openHistory: return "clock.arrow.circlepath"
    case .shortcutList: return "list.bullet.rectangle"
    }
  }

  /// Default in-group order for customizable items of a group.
  static func defaultOrder(for group: MenuBarItemGroup) -> [MenuBarItemKind] {
    allCases.filter { $0.group == group }
  }
}
