//
//  DictationInserter.swift
//  Matter
//
//  Delivers a finished dictation. When the focused element is a text field
//  the text is pasted into it with a synthesized ⌘V, then Matter checks the
//  field really changed:
//  - it did: whatever you had copied before (a link, an image) is put back
//    on the clipboard, so dictating never costs you your copy;
//  - it didn't, or there is no field: the text stays on the clipboard for a
//    manual ⌘V.
//  Needs Accessibility (already used for capture shortcuts).
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum DictationInserter {
  struct Result {
    var inserted: Bool
    var appName: String?
  }

  static func deliver(_ text: String) async -> Result {
    let pasteboard = NSPasteboard.general
    let previous = PasteboardSnapshot(pasteboard)
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    let ours = pasteboard.changeCount

    let appName = NSWorkspace.shared.frontmostApplication?.localizedName
    guard let element = focusedTextElement() else { return Result(inserted: false, appName: appName) }
    let before = fingerprint(of: element)
    postPaste()

    // The app reads the clipboard when it handles ⌘V; give it time, then
    // see whether the field changed.
    var landed = before == nil // can't read the field: trust the paste
    for _ in 0..<6 where !landed {
      try? await Task.sleep(for: .milliseconds(80))
      if let after = fingerprint(of: element), after != before { landed = true }
    }
    guard landed else { return Result(inserted: false, appName: appName) }

    // Put back what was there, unless you copied something new meanwhile.
    try? await Task.sleep(for: .milliseconds(250))
    if pasteboard.changeCount == ours { previous.restore(to: pasteboard) }
    return Result(inserted: true, appName: appName)
  }

  /// The focused element's text length and caret: changes when a paste lands.
  private static func fingerprint(of element: AXUIElement) -> String? {
    var parts: [String] = []
    var count: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count) == .success,
       let n = count as? Int {
      parts.append("n\(n)")
    } else {
      var value: CFTypeRef?
      if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
         let string = value as? String {
        parts.append("v\(string.count)")
      }
    }
    var range: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
       let range, CFGetTypeID(range) == AXValueGetTypeID() {
      var cf = CFRange()
      if AXValueGetValue(range as! AXValue, .cfRange, &cf) { parts.append("r\(cf.location),\(cf.length)") }
    }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }


  private static func focusedTextElement() -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    let system = AXUIElementCreateSystemWide()
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    let element = focused as! AXUIElement

    var roleValue: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
    let role = roleValue as? String ?? ""
    let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
    if textRoles.contains(role) { return element }

    // In Matter itself a stray ⌘V imports into the Base; only real fields.
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
      return nil
    }

    // Custom editors (web views, Electron, code editors) rarely use a text
    // role but expose a settable value or selection.
    for attribute in [kAXSelectedTextRangeAttribute, kAXValueAttribute] {
      var settable = DarwinBoolean(false)
      if AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success, settable.boolValue {
        return element
      }
    }
    return nil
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

/// Every item and type on the clipboard, so it can be put back exactly.
@MainActor
struct PasteboardSnapshot {
  private let items: [[(NSPasteboard.PasteboardType, Data)]]

  init(_ pasteboard: NSPasteboard) {
    items = (pasteboard.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    }
  }

  var isEmpty: Bool { items.isEmpty }

  func restore(to pasteboard: NSPasteboard) {
    guard !items.isEmpty else { return }
    pasteboard.clearContents()
    pasteboard.writeObjects(items.map { entries in
      let item = NSPasteboardItem()
      for (type, data) in entries { item.setData(data, forType: type) }
      return item
    })
  }
}
