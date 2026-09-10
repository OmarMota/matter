//
//  CrashReportService.swift
//  Matter
//
//  Snapzy uploaded diagnostic bundles to a bug-report website. Matter is
//  private and local-first: this just points the user at the local log folder
//  (~/Library/Logs/Matter/). Nothing leaves the machine.
//
//  Kept as a single entry point so the status-bar menu and preferences (which
//  still surface a "Report a Problem" affordance) compile unchanged.
//

import AppKit

enum CrashReportService {

  /// Where the local diagnostic logs live. Used by the preferences row that
  /// previously linked to a website.
  static var bugReportURL: URL {
    DiagnosticLogger.shared.logDirectoryURL
  }

  /// Reveal the local logs so the user can inspect or attach them manually.
  @MainActor
  @discardableResult
  static func presentAlert() -> Bool {
    let logsURL = DiagnosticLogger.shared.logDirectoryURL

    let alert = NSAlert()
    alert.messageText = L10n.CrashReport.alertTitle
    alert.informativeText = L10n.CrashReport.alertMessageNoLogBundle
    alert.alertStyle = .informational
    alert.addButton(withTitle: L10n.CrashReport.submit)
    alert.addButton(withTitle: L10n.CrashReport.dismiss)

    let response = alert.runModal()
    if response == .alertFirstButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting([logsURL])
      return true
    }
    return false
  }
}
