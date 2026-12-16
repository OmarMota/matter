//
//  StalePrivacyGrant.swift
//  Matter
//
//  A switch in Privacy & Security that is on but does nothing. macOS keeps each
//  grant with the signature of the build that asked for it: a build signed
//  ad hoc (up to 2.1.0-beta.4) leaves a grant no later build matches, so the
//  switch shows Matter as allowed while macOS keeps refusing it, and turning it
//  off and on does not help. Clearing Matter's own entry before asking again
//  lets macOS write a fresh one for this build.
//

import Foundation

enum StalePrivacyGrant {
  enum Service: String {
    case screenCapture = "ScreenCapture"
    case accessibility = "Accessibility"
  }

  /// Removes Matter's entry for `service`. Call only when macOS refuses the
  /// permission: an entry that works is never touched.
  static func clear(_ service: Service) {
    guard let bundleID = Bundle.main.bundleIdentifier,
          ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
    process.arguments = ["reset", service.rawValue, bundleID]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
    } catch {}
  }
}
