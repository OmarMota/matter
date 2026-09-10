//
//  URLAssetImporter.swift
//  Matter
//
//  Saves media from the web (§9). A URL that points straight at an image or
//  video is downloaded as-is. A normal web page is fetched, its Open Graph
//  image downloaded, and its title / canonical URL / domain kept as
//  provenance — never mixed with AI metadata.
//
//  Deliberately small: no headless browser, no per-platform scrapers. Those
//  can layer on later behind the same importer.
//

import Foundation
import UniformTypeIdentifiers
import os.log

private let logger = Logger(subsystem: "Matter", category: "URLImport")

struct URLAssetImporter: AssetImporter {
  static let mediaExtensions: Set<String> = FileAssetImporter.acceptedExtensions

  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    config.httpAdditionalHeaders = [
      "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) Matter/1.0",
    ]
    return URLSession(configuration: config)
  }()

  func canHandle(_ request: AssetImportRequest) -> Bool {
    if case .webURL = request.source { return true }
    return false
  }

  func stage(_ request: AssetImportRequest, importsDirectory: URL) async throws -> StagedAsset {
    guard case let .webURL(url) = request.source else {
      throw AssetImportError.noImporter(request)
    }

    // 1. Fetch the URL. If it *is* the media, keep it.
    let (data, response) = try await get(url)
    let contentType = (response.mimeType
      ?? (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"))?
      .lowercased() ?? ""

    if contentType.hasPrefix("image/") || contentType.hasPrefix("video/") {
      let ext = Self.extension(forContentType: contentType) ?? url.pathExtension.lowercased()
      let dest = try write(data, ext: ext.isEmpty ? "bin" : ext, into: importsDirectory)
      return StagedAsset(
        stagedURL: dest,
        originalFileName: url.lastPathComponent.isEmpty ? "download.\(ext)" : url.lastPathComponent,
        discoveredProvenance: AssetProvenance.webpage(url: url)
      )
    }

    // 2. Otherwise treat it as HTML: pull Open Graph tags, download the image.
    guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
      throw AssetImportError.stagingFailed(URLImportError.notMedia(url))
    }
    let og = OpenGraph(html: html, base: (response.url ?? url))

    guard let imageURL = og.imageURL else {
      throw AssetImportError.stagingFailed(URLImportError.noImageFound(url))
    }
    let (imageData, imageResponse) = try await get(imageURL)
    let imageType = (imageResponse.mimeType
      ?? (imageResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"))?.lowercased() ?? ""
    let ext = Self.extension(forContentType: imageType)
      ?? (imageURL.pathExtension.isEmpty ? "jpg" : imageURL.pathExtension.lowercased())
    let dest = try write(imageData, ext: ext, into: importsDirectory)

    let provenance = AssetProvenance(
      urlString: (og.canonicalURL ?? response.url ?? url).absoluteString,
      domain: (og.canonicalURL ?? url).host,
      title: og.title,
      author: og.siteName,
      publishedAt: nil
    )
    let name = (og.title.map { $0.replacingOccurrences(of: "/", with: "-") } ?? url.host ?? "web")
      + "." + ext
    return StagedAsset(stagedURL: dest, originalFileName: name, discoveredProvenance: provenance)
  }

  // MARK: -

  private func get(_ url: URL) async throws -> (Data, URLResponse) {
    do {
      return try await session.data(from: url)
    } catch {
      throw AssetImportError.stagingFailed(error)
    }
  }

  private func write(_ data: Data, ext: String, into dir: URL) throws -> URL {
    let dest = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    do { try data.write(to: dest, options: .atomic) }
    catch { throw AssetImportError.stagingFailed(error) }
    return dest
  }

  static func `extension`(forContentType type: String) -> String? {
    let base = type.split(separator: ";").first.map(String.init) ?? type
    if let ut = UTType(mimeType: base.trimmingCharacters(in: .whitespaces)),
       let ext = ut.preferredFilenameExtension {
      return ext
    }
    switch base {
    case "image/jpeg": return "jpg"
    case "image/png": return "png"
    case "image/gif": return "gif"
    case "image/webp": return "webp"
    case "video/mp4": return "mp4"
    case "video/quicktime": return "mov"
    default: return nil
    }
  }
}

enum URLImportError: LocalizedError {
  case notMedia(URL)
  case noImageFound(URL)

  var errorDescription: String? {
    switch self {
    case let .notMedia(url): return "\(url.host ?? url.absoluteString) didn't return an image."
    case let .noImageFound(url): return "No preview image found at \(url.host ?? url.absoluteString)."
    }
  }
}

/// Minimal Open Graph / HTML metadata scrape (regex, no DOM).
struct OpenGraph {
  let title: String?
  let imageURL: URL?
  let canonicalURL: URL?
  let siteName: String?

  init(html: String, base: URL) {
    func meta(_ property: String) -> String? {
      // <meta property="og:image" content="...">  (attribute order varies)
      let patterns = [
        "<meta[^>]+(?:property|name)=[\"']\(property)[\"'][^>]+content=[\"']([^\"']+)[\"']",
        "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+(?:property|name)=[\"']\(property)[\"']",
      ]
      for p in patterns {
        if let r = html.range(of: p, options: [.regularExpression, .caseInsensitive]) {
          let m = String(html[r])
          if let c = m.range(of: "content=[\"']([^\"']+)[\"']", options: [.regularExpression, .caseInsensitive]) {
            return String(m[c])
              .replacingOccurrences(of: "content=", with: "")
              .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
              .htmlDecoded
          }
        }
      }
      return nil
    }
    func link(_ rel: String) -> String? {
      let p = "<link[^>]+rel=[\"']\(rel)[\"'][^>]+href=[\"']([^\"']+)[\"']"
      guard let r = html.range(of: p, options: [.regularExpression, .caseInsensitive]) else { return nil }
      let m = String(html[r])
      guard let c = m.range(of: "href=[\"']([^\"']+)[\"']", options: [.regularExpression, .caseInsensitive]) else { return nil }
      return String(m[c]).replacingOccurrences(of: "href=", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
    func titleTag() -> String? {
      guard let r = html.range(of: "<title[^>]*>([^<]+)</title>", options: [.regularExpression, .caseInsensitive]) else { return nil }
      return String(html[r]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines).htmlDecoded
    }

    title = meta("og:title") ?? meta("twitter:title") ?? titleTag()
    siteName = meta("og:site_name")
    imageURL = (meta("og:image") ?? meta("twitter:image") ?? meta("twitter:image:src"))
      .flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
    canonicalURL = (link("canonical") ?? meta("og:url")).flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
  }
}

private extension String {
  var htmlDecoded: String {
    replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&apos;", with: "'")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
  }
}
