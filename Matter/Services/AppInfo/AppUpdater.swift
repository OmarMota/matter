//
//  AppUpdater.swift
//  Matter
//
//  Matter is local-first and does not auto-update: the Sparkle dependency,
//  appcast feed, and installer service were removed from the Snapzy fork.
//
//  These types are inert stand-ins so the surviving "Check for Updates" UI
//  (menu item, About / General preference rows) still compiles. They do
//  nothing and never touch the network.
//
//  TODO(matter): remove the update UI entirely, then delete this file.
//

import Foundation
import os.log

private let logger = Logger(subsystem: "Matter", category: "AppUpdater")

enum UpdateChannel: String, CaseIterable {
  case stable
  case beta
}

/// No-op replacement for Sparkle's `SPUUpdater`.
final class AppUpdater {
  /// Backed by UserDefaults only so the preference toggles keep their state;
  /// nothing acts on these values.
  var automaticallyChecksForUpdates: Bool {
    get { UserDefaults.standard.bool(forKey: "matter.updates.checkAutomatically") }
    set { UserDefaults.standard.set(newValue, forKey: "matter.updates.checkAutomatically") }
  }

  var automaticallyDownloadsUpdates: Bool {
    get { UserDefaults.standard.bool(forKey: "matter.updates.downloadAutomatically") }
    set { UserDefaults.standard.set(newValue, forKey: "matter.updates.downloadAutomatically") }
  }

  var lastUpdateCheckDate: Date? { nil }

  func checkForUpdates() {
    logger.info("Check for updates requested — Matter has no update feed; ignoring.")
  }
}

final class UpdaterManager {
  static let shared = UpdaterManager()

  static var channel: UpdateChannel {
    UpdateChannel(rawValue: UserDefaults.standard.string(forKey: PreferencesKeys.updateChannel) ?? "") ?? .stable
  }

  let updater = AppUpdater()

  private init() {}

  func checkForUpdates() {
    updater.checkForUpdates()
  }
}
