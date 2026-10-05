//
//  QuickAccessScreenAnchor.swift
//  Matter
//
//  Tracks which display the quick access panel is pinned to so multi-monitor
//  captures keep the panel on the screen the user is capturing on (#467).
//

import AppKit

/// Remembers the display a floating panel was placed on.
///
/// Every reposition (corner preference, resize, slide-out) resolves against
/// the anchored screen, not the cursor, so the panel never teleports mid
/// animation. It moves only on purpose: a new capture, or the controller's
/// pointer follow (which skips while a mouse button is down, so dragging a
/// capture to the other display doesn't pull the panel along).
struct QuickAccessScreenAnchor {

  private(set) var displayID: CGDirectDisplayID?

  /// Pin to `screen`. Returns `true` only when this changes the anchored display.
  @discardableResult
  mutating func anchor(to screen: NSScreen) -> Bool {
    let newDisplayID = ScreenUtility.displayID(of: screen)
    guard newDisplayID != displayID else { return false }
    displayID = newDisplayID
    return true
  }

  /// Pin to the screen the cursor is on. Returns `true` when the display changed.
  @discardableResult
  mutating func anchorToActiveScreen() -> Bool {
    anchor(to: ScreenUtility.activeScreen())
  }

  /// Screen to position against: the anchored display while it is still
  /// connected, otherwise the active screen (display unplugged or never set).
  var screen: NSScreen {
    guard let displayID, let screen = ScreenUtility.screen(withDisplayID: displayID) else {
      return ScreenUtility.activeScreen()
    }
    return screen
  }
}
