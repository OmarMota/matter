//
//  PDFCompressionEngine.swift
//  Matter
//
//  Compresses a PDF at several quality levels in parallel so the UI can show
//  the real size of every option before the user picks one. Port of the
//  standalone "Comprimi PDF" tool: Ghostscript for the lossy levels, qpdf for
//  the lossless one. Both are Homebrew tools found on the user's PATH; nothing
//  leaves the Mac.
//

import Foundation

struct PDFCompressionPreset: Identifiable, Hashable, Sendable {
  enum Engine: Sendable { case qpdf, ghostscript }

  let id: String
  let name: String
  /// Short technical label shown under the card title.
  let spec: String
  let engine: Engine
  var dpi: Int = 0
  /// Ghostscript `-dPDFSETTINGS` base profile.
  var base: String = "/ebook"
  /// JPEG QFactor; when set, existing JPEGs are re-encoded at this quality.
  var qFactor: Double?
  var grayscale = false
  var isRecommended = false

  /// Ordered from least to most aggressive: the target-size picker relies on
  /// this to choose the highest-quality option that fits.
  static let all: [PDFCompressionPreset] = [
    .init(id: "lossless", name: "Lossless", spec: "Same pixels · rebuilt structure", engine: .qpdf),
    .init(id: "high", name: "High quality", spec: "200 dpi", engine: .ghostscript, dpi: 200, base: "/printer"),
    .init(id: "balanced", name: "Balanced", spec: "150 dpi · JPEG medium", engine: .ghostscript, dpi: 150, qFactor: 0.76, isRecommended: true),
    .init(id: "strong", name: "Strong", spec: "100 dpi · JPEG low", engine: .ghostscript, dpi: 100, qFactor: 1.3),
    .init(id: "extreme", name: "Extreme", spec: "72 dpi · JPEG very low", engine: .ghostscript, dpi: 72, qFactor: 2.0),
    .init(id: "extremeGray", name: "Extreme B/W", spec: "72 dpi · greyscale", engine: .ghostscript, dpi: 72, qFactor: 2.0, grayscale: true),
  ]

  /// Suffix for the saved file name, e.g. "report-150dpi.pdf".
  var fileSuffix: String {
    switch engine {
    case .qpdf: return "optimized"
    case .ghostscript: return grayscale ? "\(dpi)dpi-bw" : "\(dpi)dpi"
    }
  }
}

enum PDFCompressionError: LocalizedError {
  case toolMissing(String)
  case failed(String)
  case emptyOutput

  var errorDescription: String? {
    switch self {
    case .toolMissing(let tool): return "\(tool) not found. Install it with: brew install ghostscript qpdf"
    case .failed(let message): return message
    case .emptyOutput: return "The compressed file came out empty."
    }
  }
}

nonisolated enum PDFCompressionEngine {
  private static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

  static func toolURL(_ name: String) -> URL? {
    let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    for dir in searchPaths + envPaths {
      let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    return nil
  }

  static var ghostscriptURL: URL? { toolURL("gs") }
  static var qpdfURL: URL? { toolURL("qpdf") }

  /// Compresses `source` into `output` with `preset`. Blocking; call off the main actor.
  static func compress(_ source: URL, preset: PDFCompressionPreset, to output: URL) throws {
    switch preset.engine {
    case .qpdf:
      guard let qpdf = qpdfURL else { throw PDFCompressionError.toolMissing("qpdf") }
      // Exit code 3 = warnings only; the file is still valid.
      try run(qpdf, [
        "--object-streams=generate", "--compress-streams=y", "--recompress-flate",
        "--compression-level=9", "--remove-unreferenced-resources=yes", source.path, output.path,
      ], acceptedExitCodes: [0, 3])
    case .ghostscript:
      guard let gs = ghostscriptURL else { throw PDFCompressionError.toolMissing("Ghostscript") }
      try run(gs, ghostscriptArguments(preset, source: source, output: output))
    }
    let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard size > 0 else { throw PDFCompressionError.emptyOutput }
  }

  static func ghostscriptArguments(_ p: PDFCompressionPreset, source: URL, output: URL) -> [String] {
    var args = [
      "-q", "-dNOPAUSE", "-dBATCH", "-dSAFER", "-sDEVICE=pdfwrite",
      "-dCompatibilityLevel=1.5", "-dPDFSETTINGS=\(p.base)",
      "-dDetectDuplicateImages=true", "-dCompressFonts=true", "-dSubsetFonts=true",
      "-dAutoRotatePages=/None",
      "-dDownsampleColorImages=true", "-dDownsampleGrayImages=true", "-dDownsampleMonoImages=true",
      "-dColorImageDownsampleType=/Bicubic", "-dGrayImageDownsampleType=/Bicubic",
      "-dColorImageResolution=\(p.dpi)", "-dGrayImageResolution=\(p.dpi)",
      "-dMonoImageResolution=\(max(p.dpi * 2, 200))",
      "-dColorImageDownsampleThreshold=1.0", "-dGrayImageDownsampleThreshold=1.0",
      "-dMonoImageDownsampleThreshold=1.0",
    ]
    if p.grayscale {
      args += ["-sColorConversionStrategy=Gray", "-dProcessColorModel=/DeviceGray"]
    }
    if let q = p.qFactor {
      // Force re-encoding of JPEGs already in the file, at the chosen quality.
      let jpeg = "<< /QFactor \(q) /Blend 1 /HSamples [2 1 1 2] /VSamples [2 1 1 2] >>"
      args += [
        "-dPassThroughJPEGImages=false", "-sOutputFile=\(output.path)",
        "-c", "<< /AutoFilterColorImages false /AutoFilterGrayImages false "
          + "/ColorImageFilter /DCTEncode /GrayImageFilter /DCTEncode "
          + "/ColorImageDict \(jpeg) /GrayImageDict \(jpeg) >> setdistillerparams",
      ]
    } else {
      args.append("-sOutputFile=\(output.path)")
    }
    return args + ["-f", source.path]
  }

  private static func run(_ tool: URL, _ arguments: [String], acceptedExitCodes: Set<Int32> = [0]) throws {
    let process = Process()
    process.executableURL = tool
    process.arguments = arguments
    let stderr = Pipe()
    process.standardError = stderr
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard acceptedExitCodes.contains(process.terminationStatus) else {
      let message = String(decoding: errorData, as: UTF8.self)
        .split(separator: "\n").last.map(String.init) ?? "exit \(process.terminationStatus)"
      throw PDFCompressionError.failed(message)
    }
  }
}
