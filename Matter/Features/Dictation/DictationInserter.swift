//
//  DictationInserter.swift
//  Matter
//
//  Delivers a finished dictation. It is pasted with a synthesized ⌘V when a
//  text field has focus in the app you started dictating in. Then whatever
//  you had copied before (a link, an image) goes back on the clipboard, so
//  dictating never costs you your copy (the dictation stays in ⌥⌘V history).
//  Only when there is no field, or you moved to another app meanwhile, is
//  nothing pasted: the text stays on the clipboard and the widget shows it,
//  with Paste to drop it into whatever field you click next.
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

  /// The copy a pasted dictation still has to put back, and the clipboard
  /// count of that dictation.
  private static var awaitingRestore: (previous: PasteboardSnapshot, ours: Int)?

  /// `startedIn`: the app that was in front when dictation began; if
  /// another one is in front now, nothing is pasted. Returns as soon as the
  /// paste is sent, so the widget and the sound answer with it; the
  /// clipboard gets its copy back a moment later, on its own.
  static func deliver(_ text: String, startedIn: pid_t? = nil) async -> Result {
    let pasteboard = NSPasteboard.general
    // A dictation right after another: the copy to put back is still the
    // one from before the first.
    let previous: PasteboardSnapshot
    if let pending = awaitingRestore, pasteboard.changeCount == pending.ours {
      previous = pending.previous
    } else {
      previous = PasteboardSnapshot(pasteboard)
    }
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    let ours = pasteboard.changeCount

    let front = NSWorkspace.shared.frontmostApplication
    let appName = front?.localizedName
    if let startedIn, front?.processIdentifier != startedIn { return Result(inserted: false, appName: appName) }
    guard let element = await focusedTextElement() else { return Result(inserted: false, appName: appName) }
    let before = fingerprint(of: element)
    postPaste()

    awaitingRestore = (previous, ours)
    Task {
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
      if awaitingRestore?.ours == ours { awaitingRestore = nil }
    }
    return Result(inserted: true, appName: appName)
  }

  /// Paste on request (the card's Paste button): into the field focused
  /// now, whatever the app. Without a field nothing is sent: a ⌘V nobody
  /// takes only makes the app in front beep (and in Matter itself it would
  /// import into the Base).
  @discardableResult
  static func pasteNow(_ text: String) async -> Bool {
    guard await focusedTextElement() != nil else { return false }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    postPaste()
    return true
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


  private static func focusedTextElement() async -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    if let element = focusedElement() { return textElement(element) }
    // Electron apps (Slack, VS Code, Notion…) and Chromium only build their
    // accessibility tree once asked to; ask the app in front, then look again.
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    for _ in 0..<4 {
      try? await Task.sleep(for: .milliseconds(60))
      if let element = focusedElement() ?? focusedElement(in: appElement) { return textElement(element) }
    }
    return nil
  }

  private static func focusedElement(in container: AXUIElement = AXUIElementCreateSystemWide()) -> AXUIElement? {
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(container, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    return (focused as! AXUIElement)
  }

  private static func textElement(_ element: AXUIElement) -> AXUIElement? {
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
