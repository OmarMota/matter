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
//  Timing uses the events' own timestamps, not the moment they are handled:
//  opening the mic can hold the main thread for a few hundred milliseconds,
//  and a release handled late must not read as a long hold.
//

import AppKit

final class DictationHotkeyMonitor {
  /// Returns false when dictation could not start (still processing the
  /// last one, model not ready…), so the gesture is dropped instead of
  /// leaving a phantom hands-free session for the next tap to end.
  var onStart: () -> Bool = { true }
  var onLock: () -> Void = {}
  var onFinish: () -> Void = {}
  /// `byUser` is true for Esc (worth a "Cancelled"), false when another key
  /// pressed with Ctrl turned out to be a shortcut (stay quiet).
  var onCancel: (_ byUser: Bool) -> Void = { _ in }

  private static let holdThreshold: TimeInterval = 0.2
  private static let doubleTapWindow: TimeInterval = 0.4
  /// A hold released this soon was a slow tap, not push-to-talk: it is
  /// dropped quietly and counts as the first tap of a double-tap.
  private static let slowTapLimit: TimeInterval = 0.35

  private var monitors: [Any] = []
  private var ctrlDown = false
  private var pressedAt: TimeInterval = 0
  private var lastTapAt: TimeInterval?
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
        controlPressed(at: event.timestamp)
      } else if isControlKey, !flags.contains(.control), ctrlDown {
        controlReleased(at: event.timestamp)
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

  private func controlPressed(at time: TimeInterval) {
    ctrlDown = true
    contaminated = false
    pressedAt = time
    if locked { return } // this press may be the tap that ends the session

    isSecondPress = lastTapAt.map { time - $0 < Self.doubleTapWindow } ?? false
    if isSecondPress {
      lastTapAt = nil
      started = onStart()
      if !started { isSecondPress = false; contaminated = true }
      return
    }
    holdTimer?.invalidate()
    holdTimer = Timer.scheduledTimer(withTimeInterval: Self.holdThreshold, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        // A release still queued behind a busy main thread: Ctrl is already up.
        guard let self, self.ctrlDown, !self.contaminated, !self.started, Self.controlPhysicallyDown() else { return }
        self.started = self.onStart()
        if !self.started { self.contaminated = true }
      }
    }
  }

  private func controlReleased(at time: TimeInterval) {
    ctrlDown = false
    holdTimer?.invalidate()
    holdTimer = nil
    let held = time - pressedAt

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
    } else if started, held < Self.slowTapLimit {
      started = false
      onCancel(false)
      lastTapAt = time
    } else if started {
      started = false
      onFinish()
    } else {
      lastTapAt = time
    }
  }

  private static func controlPhysicallyDown() -> Bool {
    CGEventSource.keyState(.combinedSessionState, key: 59) || CGEventSource.keyState(.combinedSessionState, key: 62)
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
