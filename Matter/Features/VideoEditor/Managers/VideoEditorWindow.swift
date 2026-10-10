//
//  VideoEditorWindow.swift
//  Matter
//
//  Dark mode video editor window configuration
//

import AppKit
import Combine

// MARK: - Notifications

extension Notification.Name {
}

// MARK: - Editor Keys

/// The editor's single keys (brand/editor.html): V and C pick the timeline tool,
/// S cuts at the playhead, ⌫ deletes the selected piece or space, ← / → step one
/// frame and ⇧← / ⇧→ five seconds — or, with sounds selected, move them one
/// frame (⇧: ten). ⌘C / ⌘V / ⌘D copy, paste and duplicate sounds.
enum VideoEditorKeyCommand: Equatable {
  case selectTool
  case cutTool
  case cutAtPlayhead
  case deleteSelection
  case step(frames: Int)
  case jump(seconds: Double)
  /// ⌘A: every sound on the Sounds lane.
  case selectAll
  /// Esc: drop the sound selection.
  case deselect
  /// ⌘C / ⌘V / ⌘D on sounds; unused (and passed on) without sounds to act on.
  case copySounds
  case pasteSounds
  case duplicateSounds
  /// R: start or stop recording onto the armed track.
  case record
}

/// Custom NSWindow for video editing with dark mode appearance
class VideoEditorWindow: NSWindow {
  private static let activeEditorLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
  private static let copyKeyCode: UInt16 = 8 // kVK_ANSI_C
  private static let spaceKeyCode: UInt16 = 49 // kVK_Space
  private static let deleteKeyCode: UInt16 = 51 // kVK_Delete
  private static let escapeKeyCode: UInt16 = 53 // kVK_Escape
  private static let forwardDeleteKeyCode: UInt16 = 117 // kVK_ForwardDelete
  private static let leftArrowKeyCode: UInt16 = 123 // kVK_LeftArrow
  private static let rightArrowKeyCode: UInt16 = 124 // kVK_RightArrow
  private var restingLevel: NSWindow.Level = .normal
  private var themeObserver: AnyCancellable?
  var onTogglePlayback: (() -> Void)?
  /// Handles the editor's single keys; returns whether the key was used.
  var onEditorKey: ((VideoEditorKeyCommand) -> Bool)?

  /// The command a bare key stands for, or nil. Shift only changes the arrows.
  static func keyCommand(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> VideoEditorKeyCommand? {
    let relevant = modifiers.intersection([.command, .shift, .option, .control])
    if relevant == .command {
      switch characters?.lowercased() {
      case "a": return .selectAll
      case "c": return .copySounds
      case "v": return .pasteSounds
      case "d": return .duplicateSounds
      default: break
      }
    }
    if relevant.isEmpty, keyCode == escapeKeyCode { return .deselect }
    if relevant.isEmpty || relevant == .shift {
      switch keyCode {
      case leftArrowKeyCode: return relevant == .shift ? .jump(seconds: -5) : .step(frames: -1)
      case rightArrowKeyCode: return relevant == .shift ? .jump(seconds: 5) : .step(frames: 1)
      default: break
      }
    }
    guard relevant.isEmpty else { return nil }
    switch keyCode {
    case deleteKeyCode, forwardDeleteKeyCode: return .deleteSelection
    default: break
    }
    switch characters?.lowercased() {
    case "v": return .selectTool
    case "c": return .cutTool
    case "s": return .cutAtPlayhead
    case "r": return .record
    default: return nil
    }
  }

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    configure()
  }

  override func layoutIfNeeded() {
    super.layoutIfNeeded()

    layoutTrafficLights()
  }

  private func configure() {
    applyTheme()
    setupThemeObserver()

    // Enable full-size content view
    styleMask.insert(.fullSizeContentView)

    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    minSize = NSSize(width: 400, height: 300)
    isReleasedWhenClosed = false
    center()

    // Explicit normal level for proper Cmd+Tab behavior
    level = restingLevel

    // Register as managed window for normal Cmd+` cycling
    collectionBehavior = [.managed, .participatesInCycle]

    applyCornerRadius()
  }

  private func setupThemeObserver() {
    themeObserver = ThemeManager.shared.objectWillChange
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.applyTheme()
      }
  }

  func applyActiveEditorLevel() {
    level = Self.activeEditorLevel
  }

  func restoreRestingLevel() {
    level = restingLevel
  }

  func syncLevelWithFocusState() {
    level = (isKeyWindow || isMainWindow) ? Self.activeEditorLevel : restingLevel
  }

  /// Apply current theme from ThemeManager
  func applyTheme() {
    let themeManager = ThemeManager.shared
    appearance = themeManager.nsAppearance
    backgroundColor = WindowSurfacePalette.backgroundColor(for: themeManager.preferredAppearance)
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    true
  }

  override func sendEvent(_ event: NSEvent) {
    let modifiers = event.modifierFlags.intersection([
      .command, .shift, .option, .control, .function,
    ])
    if event.type == .keyDown,
       event.keyCode == Self.spaceKeyCode,
       modifiers.isEmpty,
       onTogglePlayback != nil,
       !(firstResponder is NSTextView),
       !(firstResponder is NSTextField) {
      // AVPlayerView can otherwise consume Space before the SwiftUI shortcut and
      // change its transport without updating the editor's playback state.
      if !event.isARepeat { onTogglePlayback?() }
      return
    }

    // Single keys reach the timeline unless a text field is taking input (a rename,
    // the crop's pixel fields), where ⌫ and the arrows must edit the text.
    if event.type == .keyDown,
       let onEditorKey,
       !(firstResponder is NSTextView),
       !(firstResponder is NSTextField),
       let command = Self.keyCommand(
         keyCode: event.keyCode,
         characters: event.charactersIgnoringModifiers,
         modifiers: event.modifierFlags
       ),
       onEditorKey(command) {
      return
    }

    super.sendEvent(event)
  }

  /// Do not let an unhandled copy key equivalent fall through to NSWindow's
  /// default `keyDown`, which emits the macOS alert sound. SwiftUI/text
  /// responders still get first refusal through `super`; this only consumes a
  /// Command-C that no responder in the editor can handle.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if super.performKeyEquivalent(with: event) {
      return true
    }

    let modifiers = event.modifierFlags.intersection([
      .command, .shift, .option, .control, .function,
    ])
    guard event.type == .keyDown,
          modifiers == .command,
          event.keyCode == Self.copyKeyCode
    else {
      return false
    }

    return true
  }
}
