//
//  DictationInserter.swift
//  Matter
//
//  Delivers a finished dictation. It is pasted with a synthesized ⌘V when a
//  text field has focus in the app you started dictating in. Then whatever
//  you had copied before (a link, an image) goes back on the clipboard, so
//  dictating never costs you your copy (the dictation stays in ⌥⌘V history).
//  Only when there is no field, or you moved to another app meanwhile, is
//  nothing pasted: the text stays on the clipboard and the widget shows it.
//  Many web and Electron fields don't report their contents promptly, so an
//  unconfirmed paste counts as done; it never brings up the "no field" card.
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

  /// `startedIn`: the app that was in front when dictation began; if
  /// another one is in front now, nothing is pasted.
  static func deliver(_ text: String, startedIn: pid_t? = nil) async -> Result {
    let pasteboard = NSPasteboard.general
    let previous = PasteboardSnapshot(pasteboard)
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    let ours = pasteboard.changeCount

    let front = NSWorkspace.shared.frontmostApplication
    let appName = front?.localizedName
    if let startedIn, front?.processIdentifier != startedIn { return Result(inserted: false, appName: appName) }
    guard let element = focusedTextElement() else { return Result(inserted: false, appName: appName) }
    let before = fingerprint(of: element)
    postPaste()

    // The app reads the clipboard when it handles ⌘V. If the field visibly
    // changes, it has; otherwise wait long enough that it surely has.
    var confirmed = false
    if before != nil {
      for _ in 0..<6 where !confirmed {
        try? await Task.sleep(for: .milliseconds(80))
        if let after = fingerprint(of: element), after != before { confirmed = true }
      }
    }
    try? await Task.sleep(for: .milliseconds(confirmed ? 250 : 900))
    // Put back what was there, unless you copied something new meanwhile.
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
