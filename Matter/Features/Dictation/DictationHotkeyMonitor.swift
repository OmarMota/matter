//
//  DictationHotkeyMonitor.swift
//  Matter
//
//  Turns the Control key on its own into a push-to-talk button:
//  - hold Ctrl → dictate while held, release to finish;
//  - double-tap Ctrl → hands-free, until Ctrl is tapped again (Esc cancels).
//  Ctrl used as a modifier (Ctrl+C, Ctrl-click, Ctrl+⌘…) never dictates: any
//  other key, button or modifier while it is down cancels the gesture. Audio
//  only starts once a hold is confirmed or on a double-tap's second press, so
//  the microphone indicator does not flash on every Ctrl shortcut.
//

import AppKit

final class DictationHotkeyMonitor {
  var onStart: () -> Void = {}
  var onLock: () -> Void = {}
  var onFinish: () -> Void = {}
  /// `byUser` is true for Esc (worth a "Cancelled"), false when another key
  /// pressed with Ctrl turned out to be a shortcut (stay quiet).
  var onCancel: (_ byUser: Bool) -> Void = { _ in }

  private static let holdThreshold: TimeInterval = 0.2
  private static let doubleTapWindow: TimeInterval = 0.4

  private var monitors: [Any] = []
  private var ctrlDown = false
  private var pressedAt = Date.distantPast
  private var lastTapAt: Date?
  private var contaminated = false
  private var isSecondPress = false
  private var started = false
  private var locked = false
  private var holdTimer: Timer?

  var isRunning: Bool { !monitors.isEmpty }

  func start() {
    guard monitors.isEmpty else { return }
    let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0); return $0 }) {
      monitors.append(local)
    }
  }

  func stop() {
    monitors.forEach(NSEvent.removeMonitor)
    monitors.removeAll()
    reset()
  }

  /// A hands-free session started from outside (clicking the widget): the
  /// next Ctrl tap ends it, Esc cancels it.
  func enterLockedSession() {
    locked = true
    started = true
  }

  /// Ends a hands-free session from outside (e.g. clicking the widget).
  func endLockedSession() {
    locked = false
    started = false
  }

  private func reset() {
    holdTimer?.invalidate()
    holdTimer = nil
    ctrlDown = false
    started = false
    locked = false
    lastTapAt = nil
  }

  private func handle(_ event: NSEvent) {
    switch event.type {
    case .flagsChanged:
      let flags = event.modifierFlags.intersection([.control, .command, .option, .shift, .function])
      let isControlKey = event.keyCode == 59 || event.keyCode == 62 // left / right Control
      if isControlKey, flags == .control, !ctrlDown {
        controlPressed()
      } else if isControlKey, !flags.contains(.control), ctrlDown {
        controlReleased()
      } else if ctrlDown, flags != .control {
        contaminate()
      }
    case .keyDown:
      if event.keyCode == 53, locked || started { // Esc, hands-free or while holding Ctrl
        locked = false
        started = false
        isSecondPress = false
        contaminated = true
        onCancel(true)
      } else if ctrlDown {
        contaminate()
      }
    default:
      if ctrlDown { contaminate() }
    }
  }

  private func controlPressed() {
    ctrlDown = true
    contaminated = false
    pressedAt = Date()
    if locked { return } // this press may be the tap that ends the session

    isSecondPress = lastTapAt.map { pressedAt.timeIntervalSince($0) < Self.doubleTapWindow } ?? false
    if isSecondPress {
      started = true
      onStart()
      return
    }
    holdTimer?.invalidate()
    holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdThreshold, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.ctrlDown, !self.contaminated, !self.started else { return }
        self.started = true
        self.onStart()
      }
    }
  }

  private func controlReleased() {
    ctrlDown = false
    holdTimer?.invalidate()
    holdTimer = nil
    let held = Date().timeIntervalSince(pressedAt)

    if locked {
      if !contaminated, held < 0.5 {
        locked = false
        started = false
        onFinish()
      }
      return
    }
    guard !contaminated else { return }

    if isSecondPress {
      isSecondPress = false
      lastTapAt = nil
      if held < 0.5 {
        locked = true
        onLock()
      } else {
        started = false
        onFinish()
      }
    } else if started {
      started = false
      onFinish()
    } else {
      lastTapAt = Date()
    }
  }

  private func contaminate() {
    guard !contaminated else { return }
    contaminated = true
    holdTimer?.invalidate()
    holdTimer = nil
    lastTapAt = nil
    if started, !locked {
      started = false
      isSecondPress = false
      onCancel(false)
    }
  }
}
