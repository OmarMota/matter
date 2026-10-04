//
//  CapturableAppWindows.swift
//  Matter
//
//  Matter normally keeps its own windows out of captures (they're chrome).
//  Some of its windows are content the user wants to capture — Browser
//  Studio shows a web page. Windows registered here stay on screen when
//  Matter hides its windows for a capture, and are let back in when
//  ScreenCaptureKit filters out Matter's own app.
//

import AppKit
import ScreenCaptureKit

nonisolated enum CapturableAppWindows {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var ids = Set<CGWindowID>()

  static func register(_ windowID: CGWindowID) {
    lock.lock(); defer { lock.unlock() }
    ids.insert(windowID)
  }

  static func unregister(_ windowID: CGWindowID) {
    lock.lock(); defer { lock.unlock() }
    ids.remove(windowID)
  }

  static func contains(_ windowID: CGWindowID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return ids.contains(windowID)
  }

  /// The registered windows among `content`, for `exceptingWindows:`.
  static func windows(in content: SCShareableContent) -> [SCWindow] {
    lock.lock(); defer { lock.unlock() }
    return content.windows.filter { ids.contains($0.windowID) }
  }
}
