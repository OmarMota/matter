//
//  CompressService.swift
//  Matter
//
//  "Compress with Matter" in Finder's right-click menu (Quick Actions /
//  Services) for PDFs and images, and "Convert to PDF with Matter" for Word
//  documents: the selected files open in the Compress window. Declared
//  under NSServices in Info.plist.
//

import AppKit

@MainActor
final class CompressService: NSObject {
  static let shared = CompressService()

  func register() {
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
  }

  @objc func compressFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    guard !urls.isEmpty else {
      error.pointee = "No files to compress." as NSString
      return
    }
    PDFCompressorWindowController.shared.show(loading: urls)
  }

  @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
      .filter(WordDocumentConverter.canConvert)
    guard !urls.isEmpty else {
      error.pointee = "No Word documents to convert." as NSString
      return
    }
    PDFCompressorWindowController.shared.show(loading: urls)
  }
}
