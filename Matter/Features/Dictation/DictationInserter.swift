//
//  DictationInserter.swift
//  Matter
//
//  Delivers a finished dictation: always onto the clipboard, and — when the
//  focused element is a text field — pasted straight into it with a
//  synthesized ⌘V. Needs Accessibility (already used for capture shortcuts).
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum DictationInserter {
  struct Result {
    var inserted: Bool
    var appName: String?
  }

  static func deliver(_ text: String) -> Result {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)

    let appName = NSWorkspace.shared.frontmostApplication?.localizedName
    guard focusedElementAcceptsText() else { return Result(inserted: false, appName: appName) }
    postPaste()
    return Result(inserted: true, appName: appName)
  }

  static func focusedElementAcceptsText() -> Bool {
    guard AXIsProcessTrusted() else { return false }
    let system = AXUIElementCreateSystemWide()
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return false }
    let element = focused as! AXUIElement

    var roleValue: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
    let role = roleValue as? String ?? ""
    let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
    if textRoles.contains(role) { return true }

    // In Matter itself a stray ⌘V imports into the Base; only real fields.
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
      return false
    }

    // Custom editors (web views, Electron, code editors) rarely use a text
    // role but expose a settable value or selection.
    for attribute in [kAXSelectedTextRangeAttribute, kAXValueAttribute] {
      var settable = DarwinBoolean(false)
      if AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success, settable.boolValue {
        return true
      }
    }
    return false
  }

  private static func postPaste() {
    let source = CGEventSource(stateID: .combinedSessionState)
    let key = CGKeyCode(kVK_ANSI_V)
    let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
    let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
    down?.flags = .maskCommand
    up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)
  }
}
