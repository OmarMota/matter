//
//  PDFCompressorState.swift
//  Matter
//
//  One compression job: the source PDF plus a result per preset, filled in
//  as the parallel compressions finish. Outputs live in a per-job temp folder
//  until the user saves one; the folder is removed when the job is replaced
//  or the window closes.
//

import AppKit
import Combine
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class PDFCompressorState: ObservableObject {
  enum ResultStatus {
    case running
    case done(size: Int64, outputURL: URL, preview: NSImage?)
    case failed(String)
  }

  @Published private(set) var sourceURL: URL?
  @Published private(set) var originalSize: Int64 = 0
  @Published private(set) var pageCount = 0
  @Published private(set) var originalPreview: NSImage?
  @Published private(set) var results: [String: ResultStatus] = [:]
  @Published var targetMB: String = ""
  @Published var errorMessage: String?

  let presets = PDFCompressionPreset.all
  private var workDirectory: URL?
  private var jobTask: Task<Void, Never>?

  var missingTools: [String] {
    var missing: [String] = []
    if PDFCompressionEngine.ghostscriptURL == nil { missing.append("ghostscript") }
    if PDFCompressionEngine.qpdfURL == nil { missing.append("qpdf") }
    return missing
  }

  var isRunning: Bool {
    results.values.contains { if case .running = $0 { return true } else { return false } }
  }

  /// Highest-quality finished option whose size fits the target, if one is set.
  var bestFitPresetID: String? {
    guard let mb = Double(targetMB.replacingOccurrences(of: ",", with: ".")), mb > 0 else { return nil }
    let limit = Int64(mb * 1_048_576)
    return presets.first { preset in
      if case .done(let size, _, _) = results[preset.id] { return size <= limit }
      return false
    }?.id
  }

  func load(_ url: URL) {
    guard url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) else {
      errorMessage = "\(url.lastPathComponent) is not a readable PDF."
      return
    }
    cleanup()
    errorMessage = nil
    sourceURL = url
    originalSize = Self.fileSize(url)
    pageCount = document.pageCount
    originalPreview = Self.preview(of: document)

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterPDFCompressor", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    workDirectory = directory

    results = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, ResultStatus.running) })
    let presets = presets
    jobTask = Task { [weak self] in
      await withTaskGroup(of: (String, Result<URL, Error>).self) { group in
        for preset in presets {
          group.addTask {
            let output = directory.appendingPathComponent("\(preset.id).pdf")
            do {
              try Task.checkCancellation()
              try PDFCompressionEngine.compress(url, preset: preset, to: output)
              return (preset.id, .success(output))
            } catch {
              return (preset.id, .failure(error))
            }
          }
        }
        for await (id, result) in group {
          guard let self, !Task.isCancelled else { return }
          switch result {
          case .success(let output):
            let preview = PDFDocument(url: output).flatMap(Self.preview(of:))
            self.results[id] = .done(size: Self.fileSize(output), outputURL: output, preview: preview)
          case .failure(let error):
            self.results[id] = .failed(error.localizedDescription)
          }
        }
      }
    }
  }

  /// Asks where to save the chosen option, defaulting next to the original.
  func save(presetID: String, from window: NSWindow?) {
    guard case .done(_, let outputURL, _) = results[presetID], let sourceURL else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.canCreateDirectories = true
    panel.directoryURL = sourceURL.deletingLastPathComponent()
    panel.nameFieldStringValue = sourceURL.deletingPathExtension().lastPathComponent + "-compressed.pdf"
    let write: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard response == .OK, let destination = panel.url else { return }
      do {
        if FileManager.default.fileExists(atPath: destination.path) {
          _ = try FileManager.default.replaceItemAt(destination, withItemAt: Self.copyToTemp(outputURL))
        } else {
          try FileManager.default.copyItem(at: outputURL, to: destination)
        }
        NSWorkspace.shared.activateFileViewerSelecting([destination])
      } catch {
        self?.errorMessage = error.localizedDescription
      }
    }
    if let window { panel.beginSheetModal(for: window, completionHandler: write) } else { write(panel.runModal()) }
  }

  func cleanup() {
    jobTask?.cancel()
    jobTask = nil
    if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
    workDirectory = nil
    results = [:]
  }

  // MARK: - Helpers

  nonisolated static func fileSize(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  static func preview(of document: PDFDocument) -> NSImage? {
    document.page(at: 0)?.thumbnail(of: NSSize(width: 360, height: 360), for: .mediaBox)
  }

  /// `replaceItemAt` moves its source, so hand it a disposable copy.
  private static func copyToTemp(_ url: URL) throws -> URL {
    let copy = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".pdf")
    try FileManager.default.copyItem(at: url, to: copy)
    return copy
  }

  static func formatted(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}
