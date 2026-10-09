//
//  VideoEditorProjectOpener.swift
//  Matter
//
//  Every way into a video project ends here: a `.matter` folder opened from
//  Finder or `open -a Matter`, dropped on the editor, picked with Import, or
//  named by `matter://open/video-editor?project=<path>`. The bundle is checked,
//  imported once, and opened in the editor. Opening a recording that is already
//  in Matter asks before making a second copy, so edits are never lost to a
//  silent duplicate.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
enum VideoEditorProjectOpener {
  /// The `.matter` bundle type declared in Info.plist (a folder package).
  static let bundleType = UTType("com.omarmootamri.matter.video-project")

  private static var importsInFlight: Set<String> = []

  static func openBundle(at bundleURL: URL) {
    let store = VideoEditorProjectStore.shared
    let manifest: VideoProjectManifest
    do {
      manifest = try VideoEditorProjectStore.readManifest(inBundle: bundleURL)
    } catch {
      showError(error, for: bundleURL)
      return
    }

    if let existing = store.existingProject(forBundleAt: bundleURL, manifest: manifest) {
      switch askAboutExisting(existing) {
      case .openExisting:
        VideoEditorManager.shared.openProject(existing)
        return
      case .importAgain:
        break
      case .cancel:
        return
      }
    }

    let key = bundleURL.standardizedFileURL.path
    guard !importsInFlight.contains(key) else { return }
    importsInFlight.insert(key)
    Task { @MainActor in
      defer { importsInFlight.remove(key) }
      do {
        let project = try await store.importBundle(at: bundleURL)
        VideoEditorManager.shared.openProject(project)
      } catch {
        DiagnosticLogger.shared.logError(.editor, error, "Video project import failed")
        showError(error, for: bundleURL)
      }
    }
  }

  /// Import… in the editor: choose a `.matter` folder.
  static func presentImportPanel() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.title = L10n.VideoProject.importTitle
    panel.message = L10n.VideoProject.importMessage
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = false
    panel.treatsFilePackagesAsDirectories = false
    panel.allowedContentTypes = [bundleType, .folder].compactMap { $0 }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard VideoProjectManifest.isProjectBundle(url) else {
      showError(VideoProjectManifest.ManifestError.notAProject, for: url)
      return
    }
    openBundle(at: url)
  }

  // MARK: - Alerts

  private enum ExistingChoice {
    case openExisting, importAgain, cancel
  }

  private static func askAboutExisting(_ project: VideoEditorProject) -> ExistingChoice {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = L10n.VideoProject.alreadyImportedTitle(project.record.title)
    alert.informativeText = L10n.VideoProject.alreadyImportedMessage(
      project.record.updatedAt.formatted(date: .abbreviated, time: .shortened)
    )
    alert.alertStyle = .informational
    alert.addButton(withTitle: L10n.VideoProject.openProject)
    alert.addButton(withTitle: L10n.VideoProject.importAgain)
    alert.addButton(withTitle: L10n.Common.cancel)
    switch alert.runModal() {
    case .alertFirstButtonReturn: return .openExisting
    case .alertSecondButtonReturn: return .importAgain
    default: return .cancel
    }
  }

  private static func showError(_ error: Error, for url: URL) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = L10n.VideoProject.cannotOpenTitle(url.lastPathComponent)
    alert.informativeText = error.localizedDescription
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.ok)
    alert.runModal()
  }
}
