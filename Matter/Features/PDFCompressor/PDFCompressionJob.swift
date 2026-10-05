//
//  PDFCompressionJob.swift
//  Matter
//
//  The current compression job behind the compressor page: the source PDF,
//  one result per preset (filled in as the parallel compressions finish),
//  page previews rendered on demand, and saving a chosen result. Outputs
//  live in a per-job temp folder that is removed when the job is replaced
//  or the window closes.
//

import AppKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
final class PDFCompressionJob {
  static let shared = PDFCompressionJob()

  enum Status {
    case running
    case done(size: Int64, url: URL)
    case failed(String)
  }

  private(set) var sourceURL: URL?
  private(set) var originalSize: Int64 = 0
  private(set) var pageCount = 0
  private(set) var results: [String: Status] = [:]
  private var workDirectory: URL?
  private var task: Task<Void, Never>?
  private var previewCache: [String: Data] = [:]

  // MARK: - Lifecycle

  @discardableResult
  func load(_ url: URL) -> String? {
    guard let document = PDFDocument(url: url) else { return "\(url.lastPathComponent) is not a readable PDF." }
    reset()
    ImageCompressionJob.shared.reset()
    CompressionSession.current = .pdf
    sourceURL = url
    originalSize = Self.fileSize(url)
    pageCount = document.pageCount

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterPDFCompressor", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    workDirectory = directory

    let presets = PDFCompressionPreset.all
    results = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, Status.running) })
    task = Task { [weak self] in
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
          case .success(let output): self.results[id] = .done(size: Self.fileSize(output), url: output)
          case .failure(let error): self.results[id] = .failed(error.localizedDescription)
          }
          if !self.results.values.contains(where: { if case .running = $0 { true } else { false } }) {
            MatterSound.compressDone.play()
          }
        }
      }
    }
    return nil
  }

  /// A file dropped onto the page arrives as bytes; keep it next to the outputs.
  func loadUpload(name: String, data: Data) -> String? {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterPDFCompressor-uploads", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
    do { try data.write(to: url) } catch { return error.localizedDescription }
    return load(url)
  }

  func reset() {
    task?.cancel()
    task = nil
    if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
    workDirectory = nil
    results = [:]
    previewCache = [:]
    sourceURL = nil
    originalSize = 0
    pageCount = 0
  }

  // MARK: - Previews

  /// PNG of `page` (0-based) for the original (`id == "original"`) or a preset's output.
  /// Rendered wide enough for the page's loupe, off the main actor, then cached.
  func preview(id: String, page: Int) async -> Data? {
    let key = "\(id)#\(page)"
    if let cached = previewCache[key] { return cached }
    let url: URL?
    if id == "original" {
      url = sourceURL
    } else if case .done(_, let output) = results[id] {
      url = output
    } else {
      url = nil
    }
    guard let url else { return nil }
    let data = await Task.detached(priority: .userInitiated) {
      Self.renderPNG(url: url, page: page, width: 1600)
    }.value
    if let data { previewCache[key] = data }
    return data
  }

  nonisolated private static func renderPNG(url: URL, page index: Int, width: CGFloat) -> Data? {
    guard let page = PDFDocument(url: url)?.page(at: index) else { return nil }
    let bounds = page.bounds(for: .mediaBox)
    guard bounds.width > 0 else { return nil }
    let scale = width / bounds.width
    let size = CGSize(width: width, height: (bounds.height * scale).rounded())
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return nil }
    let cg = context.cgContext
    cg.setFillColor(.white)
    cg.fill(CGRect(origin: .zero, size: size))
    cg.scaleBy(x: scale, y: scale)
    cg.translateBy(x: -bounds.minX, y: -bounds.minY)
    page.draw(with: .mediaBox, to: cg)
    return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
  }

  // MARK: - Saving

  /// Asks where to save the chosen result, defaulting next to the original.
  func save(presetID: String) -> URL? {
    guard case .done(_, let output) = results[presetID], let sourceURL else { return nil }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.canCreateDirectories = true
    if !sourceURL.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
      panel.directoryURL = sourceURL.deletingLastPathComponent()
    }
    let suffix = PDFCompressionPreset.all.first { $0.id == presetID }?.fileSuffix ?? "compressed"
    panel.nameFieldStringValue = sourceURL.deletingPathExtension().lastPathComponent + "-\(suffix).pdf"
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let destination = panel.url else { return nil }
    do {
      if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
      }
      try FileManager.default.copyItem(at: output, to: destination)
      NSWorkspace.shared.activateFileViewerSelecting([destination])
      return destination
    } catch {
      return nil
    }
  }

  // MARK: - State for the page

  func snapshot(targetMB: Double?, grayscale: Bool) -> PDFCompressionStateDTO {
    var sizes: [String: Int64] = [:]
    for (id, status) in results { if case .done(let size, _) = status { sizes[id] = size } }
    let running = results.values.contains { if case .running = $0 { true } else { false } }
    let outcome = PDFCompressionAdvisor.advise(
      sizes: sizes,
      originalSize: originalSize,
      grayscale: grayscale,
      targetBytes: targetMB.map { Int64($0 * 1_048_576) }
    )
    return PDFCompressionStateDTO(
      file: sourceURL.map { .init(name: $0.lastPathComponent, size: originalSize, pages: pageCount) },
      running: running,
      cards: running ? [] : outcome.cards.map { card in
        let preset = PDFCompressionPreset.all.first { $0.id == card.presetID }!
        return .init(intent: card.intent.rawValue, presetID: card.presetID, name: preset.name,
                     spec: preset.spec, size: card.size, fitsTarget: card.fitsTarget)
      },
      nothingToGain: !running && outcome.nothingToGain,
      targetUnreachable: !running && outcome.targetUnreachable,
      presets: PDFCompressionPreset.all.map { preset in
        var dto = PDFCompressionStateDTO.Preset(id: preset.id, name: preset.name, spec: preset.spec, status: "running")
        switch results[preset.id] {
        case .done(let size, _): dto.status = "done"; dto.size = size
        case .failed(let message): dto.status = "failed"; dto.error = message
        case .running, nil: break
        }
        return dto
      },
      missingTools: [
        PDFCompressionEngine.ghostscriptURL == nil ? "ghostscript" : nil,
        PDFCompressionEngine.qpdfURL == nil ? "qpdf" : nil,
      ].compactMap { $0 }
    )
  }

  nonisolated static func fileSize(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }
}

struct PDFCompressionStateDTO: Encodable {
  struct File: Encodable { let name: String; let size: Int64; let pages: Int }
  struct Card: Encodable {
    let intent: String
    let presetID: String
    let name: String
    let spec: String
    let size: Int64
    let fitsTarget: Bool
  }
  struct Preset: Encodable {
    let id: String
    let name: String
    let spec: String
    var status: String
    var size: Int64?
    var error: String?
  }

  let file: File?
  let running: Bool
  let cards: [Card]
  let nothingToGain: Bool
  let targetUnreachable: Bool
  let presets: [Preset]
  let missingTools: [String]
}
