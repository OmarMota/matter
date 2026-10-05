//
//  ImageCompressionJob.swift
//  Matter
//
//  Images in the Compress window: one or many, resized and re-encoded at
//  three levels for the web. JPEG by default (accepted everywhere, social
//  networks and email included); AVIF for images going on a website (about a
//  third lighter at the same look, keeps transparency, read by every current
//  browser). Images are never enlarged. Outputs live in a per-job temp
//  folder, removed when the job is replaced.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ImageCompressionFormat: String, CaseIterable, Sendable {
  case jpeg, avif

  var type: UTType { self == .jpeg ? .jpeg : UTType("public.avif") ?? .jpeg }
  var fileExtension: String { self == .jpeg ? "jpg" : "avif" }
  var label: String { self == .jpeg ? "JPEG" : "AVIF" }
}

nonisolated struct ImageCompressionPreset: Sendable {
  let id: String
  let intent: String
  let name: String
  let maxSide: CGFloat
  let quality: Double
  let suffix: String

  static let all = [
    ImageCompressionPreset(id: "quality", intent: "quality", name: "Quality", maxSide: 2560, quality: 0.85, suffix: "hq"),
    ImageCompressionPreset(id: "web", intent: "web", name: "Web", maxSide: 1920, quality: 0.72, suffix: "web"),
    ImageCompressionPreset(id: "smallest", intent: "smallest", name: "Smallest", maxSide: 1280, quality: 0.55, suffix: "small"),
  ]

  func spec(_ format: ImageCompressionFormat) -> String {
    "Up to \(Int(maxSide)) px · \(format.label) \(Int(quality * 100))"
  }
}

@MainActor
final class ImageCompressionJob {
  static let shared = ImageCompressionJob()

  struct Source {
    let url: URL
    let size: Int64
    let width: Int
    let height: Int
    let hasAlpha: Bool
  }

  enum Status {
    case running
    case done([URL])
    case failed(String)
  }

  private(set) var sources: [Source] = []
  private var results: [String: Status] = [:] // "<format>/<preset>"
  private var workDirectory: URL?
  private var tasks: [Task<Void, Never>] = []

  var isEmpty: Bool { sources.isEmpty }

  // MARK: - Lifecycle

  /// Loads the images (unreadable files are skipped); returns an error when
  /// none could be read.
  @discardableResult
  func load(_ urls: [URL]) -> String? {
    let readable = urls.compactMap(Self.inspect)
    guard !readable.isEmpty else { return "None of these files is a readable image." }
    reset()
    PDFCompressionJob.shared.reset()
    sources = readable
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterImageCompressor", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    workDirectory = directory
    CompressionSession.current = .images
    return nil
  }

  /// Adds one dropped image to the current set (or starts a new set).
  func addUpload(name: String, data: Data, startNew: Bool) -> String? {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterImageCompressor-uploads", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
    do { try data.write(to: url) } catch { return error.localizedDescription }
    let urls = (startNew ? [] : sources.map(\.url)) + [url]
    return load(urls)
  }

  func reset() {
    tasks.forEach { $0.cancel() }
    tasks = []
    if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
    workDirectory = nil
    results = [:]
    sources = []
  }

  /// Starts the three presets for `format` if they haven't run yet.
  private func ensureResults(for format: ImageCompressionFormat) {
    guard let workDirectory, !sources.isEmpty else { return }
    let sources = self.sources
    for preset in ImageCompressionPreset.all {
      let key = "\(format.rawValue)/\(preset.id)"
      guard results[key] == nil else { continue }
      results[key] = .running
      let folder = workDirectory.appendingPathComponent(key, isDirectory: true)
      tasks.append(Task { [weak self] in
        let outcome = await Task.detached(priority: .userInitiated) { () -> Result<[URL], Error> in
          do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var outputs: [URL] = []
            for (index, source) in sources.enumerated() {
              try Task.checkCancellation()
              let output = folder.appendingPathComponent("\(index).\(format.fileExtension)")
              try Self.encode(source.url, preset: preset, format: format, to: output)
              outputs.append(output)
            }
            return .success(outputs)
          } catch {
            return .failure(error)
          }
        }.value
        guard let self, !Task.isCancelled else { return }
        switch outcome {
        case .success(let urls): self.results[key] = .done(urls)
        case .failure(let error): self.results[key] = .failed(error.localizedDescription)
        }
        if !self.results.values.contains(where: { if case .running = $0 { true } else { false } }) {
          MatterSound.compressDone.play()
        }
      })
    }
  }

  // MARK: - Encoding

  nonisolated private static func inspect(_ url: URL) -> Source? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    let channel = props[kCGImagePropertyHasAlpha] as? Bool ?? false
    let alpha = channel && hasTransparentPixels(source)
    return Source(url: url, size: PDFCompressionJob.fileSize(url), width: width, height: height, hasAlpha: alpha)
  }

  /// An alpha channel isn't transparency: screenshots carry one that is
  /// fully opaque. Look at the pixels of a small copy.
  nonisolated private static func hasTransparentPixels(_ source: CGImageSource) -> Bool {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 256,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let pixels = context.data
    else { return true }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = pixels.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    for i in stride(from: 3, to: image.width * image.height * 4, by: 4) where bytes[i] < 250 {
      return true
    }
    return false
  }

  nonisolated private static func encode(
    _ url: URL, preset: ImageCompressionPreset, format: ImageCompressionFormat, to output: URL
  ) throws {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CocoaError(.fileReadCorruptFile) }
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
    let longest = CGFloat(max(width, height))
    // The thumbnail API resizes with good filtering and applies the EXIF
    // orientation, so phone photos come out upright.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Int(min(longest, preset.maxSide)),
    ]
    guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let opaque: Set<CGImageAlphaInfo> = [.none, .noneSkipFirst, .noneSkipLast]
    if format == .jpeg, !opaque.contains(image.alphaInfo) {
      image = flattenOnWhite(image) ?? image
    }
    guard let destination = CGImageDestinationCreateWithURL(output as CFURL, format.type.identifier as CFString, 1, nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    // sRGB for the web; drop camera metadata (location included).
    let properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: preset.quality,
      kCGImagePropertyOrientation: 1,
    ]
    let converted = image.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? image
    CGImageDestinationAddImage(destination, converted, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
  }

  nonisolated private static func flattenOnWhite(_ image: CGImage) -> CGImage? {
    guard let context = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.setFillColor(.white)
    context.fill(rect)
    context.draw(image, in: rect)
    return context.makeImage()
  }

  // MARK: - Page API

  func previewURL(presetID: String, format: ImageCompressionFormat, index: Int) -> URL? {
    if presetID == "original" { return sources.indices.contains(index) ? sources[index].url : nil }
    guard case .done(let urls) = results["\(format.rawValue)/\(presetID)"], urls.indices.contains(index) else { return nil }
    return urls[index]
  }

  /// One image: a save panel. Several: a folder, each saved with the
  /// preset's suffix.
  func save(presetID: String, format: ImageCompressionFormat) -> Bool {
    guard case .done(let outputs) = results["\(format.rawValue)/\(presetID)"],
          let preset = ImageCompressionPreset.all.first(where: { $0.id == presetID }) else { return false }
    NSApp.activate(ignoringOtherApps: true)
    let temp = FileManager.default.temporaryDirectory.path
    let home = sources.first.map { $0.url.deletingLastPathComponent() }
    let startIn = home.flatMap { $0.path.hasPrefix(temp) ? nil : $0 }
    func name(_ source: Source) -> String {
      source.url.deletingPathExtension().lastPathComponent + "-\(preset.suffix).\(format.fileExtension)"
    }

    var written: [URL] = []
    if outputs.count == 1, let source = sources.first {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [format.type]
      panel.canCreateDirectories = true
      panel.directoryURL = startIn
      panel.nameFieldStringValue = name(source)
      guard panel.runModal() == .OK, let destination = panel.url else { return false }
      if Self.copyReplacing(outputs[0], to: destination) { written.append(destination) }
    } else {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.prompt = "Save Here"
      panel.message = "Save \(outputs.count) images (\(preset.name), \(format.label))"
      panel.directoryURL = startIn
      guard panel.runModal() == .OK, let folder = panel.url else { return false }
      for (source, output) in zip(sources, outputs) {
        let destination = folder.appendingPathComponent(name(source))
        if Self.copyReplacing(output, to: destination) { written.append(destination) }
      }
    }
    if !written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(written) }
    return !written.isEmpty
  }

  nonisolated private static func copyReplacing(_ source: URL, to destination: URL) -> Bool {
    do {
      if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
      try FileManager.default.copyItem(at: source, to: destination)
      return true
    } catch {
      return false
    }
  }

  func snapshot(format: ImageCompressionFormat) -> ImageCompressionStateDTO {
    ensureResults(for: format)
    let originalTotal = sources.reduce(Int64(0)) { $0 + $1.size }
    let cards: [ImageCompressionStateDTO.Card] = ImageCompressionPreset.all.map { preset in
      var card = ImageCompressionStateDTO.Card(intent: preset.intent, presetID: preset.id, name: preset.name,
                                               spec: preset.spec(format), status: "running")
      switch results["\(format.rawValue)/\(preset.id)"] {
      case .done(let urls):
        card.status = "done"
        card.size = urls.reduce(Int64(0)) { $0 + PDFCompressionJob.fileSize($1) }
        card.sizes = urls.map { PDFCompressionJob.fileSize($0) }
      case .failed(let message):
        card.status = "failed"
        card.error = message
      case .running, nil:
        break
      }
      return card
    }
    return ImageCompressionStateDTO(
      files: sources.map { .init(name: $0.url.lastPathComponent, size: $0.size, width: $0.width, height: $0.height, alpha: $0.hasAlpha) },
      totalSize: originalTotal,
      format: format.rawValue,
      running: cards.contains { $0.status == "running" },
      cards: cards
    )
  }
}

struct ImageCompressionStateDTO: Encodable {
  struct File: Encodable { let name: String; let size: Int64; let width: Int; let height: Int; let alpha: Bool }
  struct Card: Encodable {
    let intent: String
    let presetID: String
    let name: String
    let spec: String
    var status: String
    var size: Int64?
    var sizes: [Int64]?
    var error: String?
  }

  let mode = "images"
  let files: [File]
  let totalSize: Int64
  let format: String
  let running: Bool
  let cards: [Card]
}

/// Which job the Compress window is showing: the last thing loaded.
@MainActor
enum CompressionSession {
  enum Mode: String { case none, pdf, images }
  static var current: Mode = .none

  static let imageTypes: [UTType] = [.png, .jpeg, .heic, .heif, .tiff, .gif, .webP, .bmp, UTType("public.avif")].compactMap { $0 }

  static func isImage(_ url: URL) -> Bool {
    guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
    return type.conforms(to: .image) && !type.conforms(to: .pdf)
  }
}
