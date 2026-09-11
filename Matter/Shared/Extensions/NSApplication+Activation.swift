//
//  NSApplication+Activation.swift
//  Matter
//
//  Matter now keeps a permanent Dock icon (INFOPLIST_KEY_LSUIElement = NO) so
//  it reads as a real app you can open, not just a menu-bar utility. This
//  used to drop back to .accessory (no Dock icon) whenever the last regular
//  window closed; several call sites across the app still call it at that
//  moment, so it stays as a deliberate no-op rather than removing every one
//  of them.
//

import AppKit

extension NSApplication {
  @MainActor
  func revertActivationPolicyToAccessoryIfNeeded(excluding closingWindow: NSWindow? = nil) {
    // Intentionally does nothing — see the note above.
  }
}
