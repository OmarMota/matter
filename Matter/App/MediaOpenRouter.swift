//
//  MediaOpenRouter.swift
//  Matter
//
//  Sends any file to the editor that fits it: videos to the video editor
//  (trim, cut, speed, zoom, export), images to the annotation editor, PDFs
//  to the compressor, `.matter` project folders to the video editor with their
//  sounds. Used by Finder "Open With → Matter", Dock drops, the "Edit a File…"
//  menu item and the Base's Edit action.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
enum MediaOpenRouter {
  enum Destination { case videoEditor, annotate, pdfCompressor }

  static let editableTypes: [UTType] = [.movie, .video, .image, .pdf]

  static func destination(for url: URL) -> Destination? {
    guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
      ?? UTType(filenameExtension: url.pathExtension)
    else { return nil }
    if type.conforms(to: .pdf) { return .pdfCompressor }
    // GIFs stay with the annotation editor, as in Snapzy.
    if type.conforms(to: .movie) || type.conforms(to: .video) { return .videoEditor }
    if type.conforms(to: .image) { return .annotate }
    return nil
  }

  /// Opens each file in its editor. Returns the files nothing could open.
  @discardableResult
  static func open(_ urls: [URL]) -> [URL] {
    var unhandled: [URL] = []
    for url in urls {
      // A `.matter` folder from a recorder: a video project with its sounds.
      if VideoProjectManifest.isProjectBundle(url) {
        VideoEditorProjectOpener.openBundle(at: url)
        continue
      }
      switch destination(for: url) {
      case .videoEditor: VideoEditorManager.shared.openEditor(for: url)
      case .annotate: AnnotateManager.shared.openAnnotation(url: url)
      case .pdfCompressor: PDFCompressorWindowController.shared.show(loading: url)
      case nil: unhandled.append(url)
      }
    }
    return unhandled
  }

  /// Opens a working copy instead of the file itself, so edits saved in the
  /// editor never touch the original (used for files owned by the Base).
  static func openCopy(of url: URL) {
    guard destination(for: url) != nil else { return }
    let directory = SandboxFileAccessManager.shared.resolvedExportDirectoryURL()
      .appendingPathComponent("Matter Edits", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let copy = uniqueURL(in: directory, for: url)
      try FileManager.default.copyItem(at: url, to: copy)
      if destination(for: url) == .videoEditor {
        // Edit the working copy, but let the editor's Replace write back to the
        // Base's own file (Save as Copy still never touches it).
        VideoEditorManager.shared.openEditor(for: copy, originalURL: url)
      } else {
        open([copy])
      }
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Could not prepare an editable copy")
      NSSound.beep()
    }
  }

  /// "Edit a File…": pick any video, image or PDF from disk.
  static func presentOpenPanel() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.title = "Edit a File"
    panel.message = "Videos open in the video editor, images in the editor, PDFs in the compressor."
    panel.allowedContentTypes = editableTypes
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK else { return }
    open(panel.urls)
  }

  private static func uniqueURL(in directory: URL, for source: URL) -> URL {
    let base = source.deletingPathExtension().lastPathComponent
    let ext = source.pathExtension
    var candidate = directory.appendingPathComponent(source.lastPathComponent)
    var index = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
      candidate = directory.appendingPathComponent("\(base) \(index)").appendingPathExtension(ext)
      index += 1
    }
    return candidate
  }
}
