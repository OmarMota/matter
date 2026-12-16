//
//  WallAPI.swift
//  Matter
//
//  Routes the Wall's local HTTP server to BaseLibraryStore (and a handful of
//  native-only actions — reveal in Finder, copy to the system pasteboard,
//  the file-open panel — that only make sense running in-process, which this
//  server always does). Runs on the main actor: BaseLibraryStore is
//  MainActor-isolated, and AppKit calls (NSWorkspace, NSPasteboard,
//  NSOpenPanel) require it anyway.
//

import AppKit
import Foundation
import UniformTypeIdentifiers
import os.log

private let logger = Logger(subsystem: "Matter", category: "WallAPI")

@MainActor
final class WallAPI {
  static let shared = WallAPI()

  private let server = LocalHTTPServer()
  private(set) var port: UInt16?

  private var store: BaseLibraryStore { .shared }

  /// Idempotent — later calls after the first are no-ops.
  func start() {
    guard port == nil else { return }
    do {
      let bound = try server.start { [weak self] request in
        await self?.handle(request) ?? .notFound()
      }
      port = bound
    } catch {
      logger.error("Failed to start the Wall's local server: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Routing

  private func handle(_ request: HTTPRequest) async -> HTTPResponse {
    let path = request.path
    switch (request.method, path) {
    case ("GET", "/"), ("GET", "/index.html"):
      return serveAsset(named: "index", ext: "html", contentType: "text/html; charset=utf-8")
    case ("GET", "/app.css"):
      return serveAsset(named: "app", ext: "css", contentType: "text/css; charset=utf-8")
    case ("GET", "/app.js"):
      return serveAsset(named: "app", ext: "js", contentType: "text/javascript; charset=utf-8")
    case ("GET", "/icons.js"):
      return serveAsset(named: "icons", ext: "js", contentType: "text/javascript; charset=utf-8")
    case ("GET", "/fonts/InstrumentSans.woff2"):
      return serveAsset(named: "InstrumentSans", ext: "woff2", contentType: "font/woff2")
    case ("GET", "/fonts/GeistMono.woff"):
      return serveAsset(named: "GeistMono", ext: "woff", contentType: "font/woff")
    case ("GET", "/fonts/ArchivoMark.woff2"):
      return serveAsset(named: "ArchivoMark", ext: "woff2", contentType: "font/woff2")

    case ("GET", "/api/storage"):
      return .json(await StorageDTO.measure(SandboxFileAccessManager.shared.resolvedExportDirectoryURL()))
    case ("POST", "/api/storage/reveal"):
      NSWorkspace.shared.open(SandboxFileAccessManager.shared.resolvedExportDirectoryURL())
      return .json(OKDTO())

    case ("GET", "/tools.js"):
      return serveAsset(named: "tools", ext: "js", contentType: "text/javascript; charset=utf-8")
    case ("GET", "/compress"), ("GET", "/compress.html"):
      return serveAsset(named: "compress", ext: "html", contentType: "text/html; charset=utf-8")
    case ("GET", "/compress.css"):
      return serveAsset(named: "compress", ext: "css", contentType: "text/css; charset=utf-8")
    case ("GET", "/compress.js"):
      return serveAsset(named: "compress", ext: "js", contentType: "text/javascript; charset=utf-8")

    case ("GET", "/api/pdf/state"):
      let target = request.query["target"].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
      return .json(PDFCompressionJob.shared.snapshot(
        targetMB: target.flatMap { $0 > 0 ? $0 : nil }, grayscale: request.query["gray"] == "1"))
    case ("POST", "/api/pdf/choose"), ("POST", "/api/compress/choose"):
      return chooseToCompress()
    case ("GET", "/api/compress/mode"):
      return .json(["mode": CompressionSession.current.rawValue])
    case ("GET", "/api/img/state"):
      let format = ImageCompressionFormat(rawValue: request.query["format"] ?? "") ?? .jpeg
      return .json(ImageCompressionJob.shared.snapshot(format: format))
    case ("POST", "/api/compress/upload"):
      guard !request.body.isEmpty else { return .badRequest("Empty upload") }
      let name = request.query["name"] ?? "file"
      let error: String?
      if name.lowercased().hasSuffix(".pdf") || WordDocumentConverter.canConvert(URL(fileURLWithPath: name)) {
        error = PDFCompressionJob.shared.loadUpload(name: name, data: request.body)
      } else {
        error = ImageCompressionJob.shared.addUpload(name: name, data: request.body, startNew: request.query["first"] == "1")
      }
      if let error { return .json(ErrorDTO(error: error), status: 422) }
      return .json(OKDTO())
    case ("POST", "/api/pdf/upload"):
      guard !request.body.isEmpty else { return .badRequest("Empty upload") }
      if let error = PDFCompressionJob.shared.loadUpload(name: request.query["name"] ?? "document.pdf", data: request.body) {
        return .json(ErrorDTO(error: error), status: 422)
      }
      return .json(OKDTO())

    case ("GET", "/api/items"):
      return .json(store.items.map(ItemDTO.init))
    case ("GET", "/api/collections"):
      return .json(store.collections.map(CollectionDTO.init))
    case ("GET", "/api/membership"):
      return .json(store.membership.mapValues { Array($0) })
    case ("GET", "/api/ai-status"):
      return aiStatus()
    case ("GET", "/api/preferences/auto-import"):
      return .json(["enabled": CaptureToBaseBridge.shared.isEnabled])
    case ("GET", "/api/preferences/auto-name"):
      return .json(["enabled": CaptureFileNamer.shared.isEnabled])
    case ("POST", "/api/preferences/auto-name"):
      if let enabled: Bool = decode(request.body, key: "enabled") {
        CaptureFileNamer.shared.isEnabled = enabled
      }
      return .json(OKDTO())
    case ("GET", "/api/preferences/capturable"):
      return .json(["enabled": BaseWindowController.shared.isCapturable])
    case ("POST", "/api/preferences/capturable"):
      if let enabled: Bool = decode(request.body, key: "enabled") {
        BaseWindowController.shared.isCapturable = enabled
      }
      return .json(OKDTO())
    case ("GET", "/api/dictation"):
      return .json(DictationStatusDTO(DictationController.shared))
    case ("POST", "/api/dictation/settings"):
      let dictation = DictationController.shared
      if let v: Bool = decode(request.body, key: "enabled") { dictation.isEnabled = v }
      if let v: Bool = decode(request.body, key: "refine") { dictation.refineEnabled = v }
      if let v: [String] = decode(request.body, key: "languages") { dictation.languages = v }
      if let v: Bool = decode(request.body, key: "widget") { dictation.showsWidget = v }
      return .json(DictationStatusDTO(dictation))
    case ("POST", "/api/dictation/prepare"):
      DictationController.shared.prepare()
      return .json(OKDTO())
    case ("POST", "/api/dictation/accessibility"):
      DictationController.shared.requestAccessibility()
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(url)
      }
      return .json(OKDTO())
    case ("POST", "/api/dictation/profile/refresh"):
      let dictation = DictationController.shared
      dictation.voiceProfile.refresh(history: dictation.history)
      return .json(DictationStatusDTO(dictation))
    case ("POST", "/api/dictation/text-model/install"):
      DictationTextModel.shared.install()
      return .json(OKDTO())
    case ("POST", "/api/dictation/clear"):
      DictationController.shared.history.clear()
      return .json(OKDTO())
    case ("POST", "/api/preferences/auto-import"):
      if let enabled: Bool = decode(request.body, key: "enabled") {
        CaptureToBaseBridge.shared.isEnabled = enabled
      }
      return .json(OKDTO())

    case ("GET", "/api/collections/suggested"):
      return .json(store.collectionSuggestions())
    case ("POST", "/api/collections/suggested/accept"):
      guard let key: String = decode(request.body, key: "key") else { return .badRequest() }
      let name: String? = decode(request.body, key: "name")
      let id = try? store.acceptCollectionSuggestion(key: key, name: name)
      return .json(["id": id ?? ""])
    case ("POST", "/api/collections/suggested/dismiss"):
      guard let key: String = decode(request.body, key: "key") else { return .badRequest() }
      store.dismissCollectionSuggestion(key: key)
      return .json(OKDTO())
    case ("POST", "/api/collections"):
      guard let name: String = decode(request.body, key: "name"), !name.isEmpty else { return .badRequest() }
      guard let id = try? store.createCollection(name: name) else { return .empty(status: 500) }
      let summary = store.collections.first { $0.id == id }
      return summary.map { .json(CollectionDTO($0)) } ?? .empty(status: 500)

    case ("POST", "/api/import/url"):
      guard let urlString: String = decode(request.body, key: "url"), let url = URL(string: urlString) else {
        return .badRequest()
      }
      let result = await store.importURL(url)
      if case .failure(let error) = result { return .json(ErrorDTO(error: error.localizedDescription), status: 500) }
      return .json(OKDTO())

    case ("POST", "/api/import/paste"):
      let result = await store.importFromPasteboard()
      if case .failure(let error) = result { return .json(ErrorDTO(error: error.localizedDescription), status: 500) }
      return .json(OKDTO())

    case ("POST", "/api/import/files"):
      return await importViaPanel()

    case ("POST", "/api/import/upload"):
      return await importUpload(name: request.query["name"], body: request.body)

    case ("POST", "/api/copy-many"):
      guard let ids: [String] = decode(request.body, key: "ids"), !ids.isEmpty else { return .badRequest() }
      copyToClipboard(ids: ids)
      return .json(OKDTO())
    case ("GET", "/api/meetings"):
      return .json(MeetingsDTO(NotetakerController.shared))
    case ("POST", "/api/meetings/start"):
      NotetakerController.shared.start(app: decode(request.body, key: "app"))
      return .json(MeetingsDTO(NotetakerController.shared))
    case ("POST", "/api/meetings/stop"):
      NotetakerController.shared.stop()
      return .json(MeetingsDTO(NotetakerController.shared))
    case ("POST", "/api/meetings/settings"):
      if let v: Bool = decode(request.body, key: "suggest") { NotetakerController.shared.suggestsAutomatically = v }
      return .json(MeetingsDTO(NotetakerController.shared))
    case ("GET", "/api/tools/state"):
      let host = WallToolHost.shared
      return .json(["detached": host.detached, "busy": host.busy])
    case ("GET", "/api/extra-tools"):
      return .json(Self.extraTools)
    case ("GET", "/api/about"):
      return .json(await AboutDTO.measure())
    case ("POST", "/api/about/reveal"):
      if let path: String = decode(request.body, key: "path"), AboutDTO.revealablePaths().contains(path) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      }
      return .json(OKDTO())
    case ("POST", "/api/setup/show"):
      MatterSetupWindowController.shared.show()
      return .json(OKDTO())
    case ("POST", "/api/report/export"):
      let url = DiagnosticReportExporter.export()
      return .json(["path": url?.path ?? ""])
    case ("POST", "/api/ai/install-vision"):
      AIModelManager.shared.isEnabled = true
      AIModelManager.shared.install()
      return .json(OKDTO())
    case ("GET", "/api/crashes"):
      return .json(["count": CrashLogCollector.count])
    case ("POST", "/api/crashes/reveal"):
      try? FileManager.default.createDirectory(at: CrashLogCollector.directory, withIntermediateDirectories: true)
      NSWorkspace.shared.open(CrashLogCollector.directory)
      return .json(OKDTO())
    case ("POST", "/api/open-external"):
      if let urlString: String = decode(request.body, key: "url"), let url = URL(string: urlString) {
        NSWorkspace.shared.open(url)
      }
      return .json(OKDTO())

    default:
      break
    }

    if let id = request.pathComponent(after: "/api/detail/") {
      if request.method == "GET" { return detail(id: id) }
      if request.method == "POST" { return updateDetail(id: id, body: request.body) }
    }
    if let id = request.pathComponent(after: "/api/text-lines/"), request.method == "GET" {
      let q = request.query
      var area: CGRect?
      if let x = q["x"].flatMap(Double.init), let y = q["y"].flatMap(Double.init),
         let w = q["w"].flatMap(Double.init), let h = q["h"].flatMap(Double.init) {
        area = CGRect(x: x, y: y, width: w, height: h)
      }
      return await textLines(id: id, area: area)
    }
    if let id = request.pathComponent(after: "/api/favorite/"), request.method == "POST" {
      return setFlag(id: id, body: request.body) { try store.setFavorite(id: $0, $1) }
    }
    if let id = request.pathComponent(after: "/api/archive/"), request.method == "POST" {
      return setFlag(id: id, body: request.body) { try store.setArchived(id: $0, $1) }
    }
    if let id = request.pathComponent(after: "/api/analyze/"), request.method == "POST" {
      try? store.runAIAnnotation(id: id)
      return .json(OKDTO())
    }
    if let id = request.pathComponent(after: "/api/assets/"), request.method == "DELETE" {
      try? store.delete(id: id, hard: true)
      return .json(OKDTO())
    }
    if let id = request.pathComponent(after: "/api/reveal/"), request.method == "POST" {
      reveal(id: id)
      return .json(OKDTO())
    }
    if let id = request.pathComponent(after: "/api/pdf/preview/"), request.method == "GET" {
      let page = max(0, (request.query["page"].flatMap(Int.init) ?? 1) - 1)
      guard let data = await PDFCompressionJob.shared.preview(id: id, page: page) else { return .notFound() }
      return HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg", "Cache-Control": "no-store"], body: data)
    }
    if let id = request.pathComponent(after: "/api/img/preview/"), request.method == "GET" {
      let format = ImageCompressionFormat(rawValue: request.query["format"] ?? "") ?? .jpeg
      let index = request.query["i"].flatMap(Int.init) ?? 0
      guard let url = ImageCompressionJob.shared.previewURL(presetID: id, format: format, index: index),
            let data = try? Data(contentsOf: url) else { return .notFound() }
      let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
      return HTTPResponse(status: 200, headers: ["Content-Type": type, "Cache-Control": "no-store"], body: data)
    }
    if let id = request.pathComponent(after: "/api/img/save/"), request.method == "POST" {
      let format = ImageCompressionFormat(rawValue: request.query["format"] ?? "") ?? .jpeg
      return .json(SavedDTO(saved: ImageCompressionJob.shared.save(presetID: id, format: format)))
    }
    if let id = request.pathComponent(after: "/api/pdf/save/"), request.method == "POST" {
      return .json(SavedDTO(saved: PDFCompressionJob.shared.save(presetID: id) != nil))
    }
    if let id = request.pathComponent(after: "/api/edit/"), request.method == "POST" {
      if let url = fileURL(forAsset: id) { MediaOpenRouter.openCopy(of: url) }
      return .json(OKDTO())
    }
    if let id = request.pathComponent(after: "/api/open-original/"), request.method == "POST" {
      openOriginal(id: id)
      return .json(OKDTO())
    }
    if let id = request.pathComponent(after: "/api/copy/"), request.method == "POST" {
      copyToClipboard(id: id)
      return .json(OKDTO())
    }
    if let rest = request.pathComponent(after: "/api/dictation/entries/"), request.method == "POST",
       let slash = rest.firstIndex(of: "/") {
      return dictationEntrySubroute(id: String(rest[..<slash]), action: String(rest[rest.index(after: slash)...]), body: request.body)
    }
    if let id = request.pathComponent(after: "/api/dictation/entries/") {
      let history = DictationController.shared.history
      if request.method == "DELETE" { history.delete(id: id); return .json(OKDTO()) }
      if request.method == "POST", let text: String = decode(request.body, key: "text") {
        history.update(id: id, text: text)
        return .json(OKDTO())
      }
    }
    if let id = request.pathComponent(after: "/api/dictation/audio/"), request.method == "GET" {
      return Self.serveFile(at: DictationHistoryStore.audioURL(for: id), rangeHeader: request.headers["range"])
    }
    if let id = request.pathComponent(after: "/api/dictation/copy/"), request.method == "POST" {
      if let entry = DictationController.shared.history.entries.first(where: { $0.id == id }) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
      }
      return .json(OKDTO())
    }
    if let rest = request.pathComponent(after: "/api/meetings/") {
      return meetingSubroute(rest, method: request.method, body: request.body)
    }
    if let tool = request.pathComponent(after: "/api/tools/"), request.method == "POST" {
      return openTool(tool)
    }
    if let rest = request.pathComponent(after: "/api/collections/") {
      return collectionSubroute(rest, method: request.method, body: request.body)
    }
    if let id = request.pathComponent(after: "/media/original/"), request.method == "GET" {
      return serveMedia(id: id, thumbnail: false, rangeHeader: request.headers["range"])
    }
    if let id = request.pathComponent(after: "/media/thumbnail/"), request.method == "GET" {
      return serveMedia(id: id, thumbnail: true, rangeHeader: request.headers["range"])
    }

    return .notFound()
  }

  // MARK: - Collections sub-routes: /api/collections/{id}/rename, /{id}, /{id}/members/{assetID}

  private func collectionSubroute(_ rest: String, method: String, body: Data) -> HTTPResponse {
    let parts = rest.split(separator: "/").map(String.init)
    guard let collectionID = parts.first else { return .notFound() }

    if parts.count == 1, method == "DELETE" {
      try? store.deleteCollection(id: collectionID)
      return .json(OKDTO())
    }
    if parts.count == 2, parts[1] == "rename", method == "POST" {
      if let name: String = decode(body, key: "name"), !name.isEmpty {
        try? store.renameCollection(id: collectionID, to: name)
      }
      return .json(OKDTO())
    }
    if parts.count == 3, parts[1] == "members", method == "POST" {
      let assetID = parts[2]
      let value: Bool = decode(body, key: "value") ?? true
      try? store.setAsset(assetID, inCollection: collectionID, value)
      return .json(OKDTO())
    }
    return .notFound()
  }

  // MARK: - Dictations: /api/dictation/entries/{id}/meeting, /{id}/discussion

  private func dictationEntrySubroute(id: String, action: String, body: Data) -> HTTPResponse {
    switch action {
    case "meeting":
      // {"meetingID": "…"} adds the dictation to that meeting; null takes it out.
      let meetingID: String? = decode(body, key: "meetingID")
      if let meetingID, NotetakerController.shared.store.meeting(meetingID) == nil { return .notFound() }
      DictationController.shared.history.assign(id: id, to: meetingID)
      return .json(OKDTO())
    case "discussion":
      guard let meetingID = NotetakerController.shared.startDiscussion(from: id) else { return .notFound() }
      return .json(["id": meetingID])
    default:
      return .notFound()
    }
  }

  // MARK: - Meetings: /api/meetings/{id}, /{id}/process, /{id}/summarize, /{id}/copy

  private func meetingSubroute(_ rest: String, method: String, body: Data) -> HTTPResponse {
    let parts = rest.split(separator: "/").map(String.init)
    guard let id = parts.first else { return .notFound() }
    let notetaker = NotetakerController.shared
    if parts.count == 1, method == "GET" {
      guard let meeting = notetaker.store.meeting(id) else { return .notFound() }
      return .json(MeetingDetailDTO(meeting: meeting, dictated: DictationController.shared.history.entries(inMeeting: id)))
    }
    if parts.count == 1, method == "DELETE" {
      notetaker.delete(id)
      return .json(OKDTO())
    }
    guard parts.count == 2, method == "POST" else { return .notFound() }
    switch parts[1] {
    case "process":
      Task { await notetaker.process(id) }
    case "summarize":
      Task { await notetaker.summarize(id) }
    case "prompt":
      Task { await notetaker.writePrompt(id) }
    case "copy":
      guard let meeting = notetaker.store.meeting(id) else { return .notFound() }
      let what: String = decode(body, key: "what") ?? "notes"
      let text = switch what {
      case "transcript": MeetingSummarizer.transcriptText(meeting)
      case "prompt": meeting.prompt ?? ""
      default: MeetingSummarizer.markdown(meeting)
      }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    case "rename":
      let title = (decode(body, key: "title") as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !title.isEmpty else { return .badRequest() }
      notetaker.store.update(id) {
        $0.title = title
        $0.titleIsCustom = true
      }
    default:
      return .notFound()
    }
    return .json(OKDTO())
  }

  // MARK: - Detail

  private func detail(id: String) -> HTTPResponse {
    guard let detail = try? store.assetDetail(id: id) else { return .notFound() }
    return .json(DetailDTO(detail, collectionIDs: store.collectionIDs(forAsset: id)))
  }

  /// The text of an image — or of one area of it — with the place of each
  /// line, for selecting it in the detail view.
  private func textLines(id: String, area: CGRect?) async -> HTTPResponse {
    guard let location = store.location, let detail = try? store.assetDetail(id: id) else { return .notFound() }
    let url = location.url(forRelativePath: detail.asset.storedRelativePath)
    let lines = await Task.detached(priority: .userInitiated) { (try? ImageTextLines.recognize(in: url, area: area)) ?? [] }.value
    return .json(["lines": lines])
  }

  private func updateDetail(id: String, body: Data) -> HTTPResponse {
    guard let current = try? store.assetDetail(id: id) else { return .notFound() }
    guard let edit: MetadataEditDTO = decode(body) else { return .badRequest() }

    var next = AssetUserMetadataEdit(from: current.user)
    if let v = edit.customTitle { next.customTitle = v.isEmpty ? nil : v }
    if let v = edit.notes { next.notes = v.isEmpty ? nil : v }
    if let v = edit.manualTags { next.manualTags = v }
    if let v = edit.removedAITags { next.removedAITags = v }
    if let v = edit.isFavorite { next.isFavorite = v }
    if let v = edit.isArchived { next.isArchived = v }

    do {
      try store.setUserMetadata(id: id, next)
    } catch {
      return .json(ErrorDTO(error: error.localizedDescription), status: 500)
    }
    return detail(id: id)
  }

  private func setFlag(id: String, body: Data, apply: (String, Bool) throws -> Void) -> HTTPResponse {
    let value: Bool = decode(body, key: "value") ?? true
    try? apply(id, value)
    return .json(OKDTO())
  }

  // MARK: - Native-only actions

  private func fileURL(forAsset id: String) -> URL? {
    guard let location = store.location, let detail = try? store.assetDetail(id: id) else { return nil }
    return location.url(forRelativePath: detail.asset.storedRelativePath)
  }

  private func reveal(id: String) {
    guard let url = fileURL(forAsset: id) else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private func openOriginal(id: String) {
    guard let url = fileURL(forAsset: id) else { return }
    NSWorkspace.shared.open(url)
  }

  /// Images copy as the file plus real image data (PNG included, which is
  /// all browsers and web chats read), so they paste inline anywhere;
  /// videos and documents (no universal "copy as data" convention) copy as
  /// a file reference.
  private func copyToClipboard(id: String) {
    guard let url = fileURL(forAsset: id), let detail = try? store.assetDetail(id: id) else { return }
    if detail.asset.kind == .image || detail.asset.kind == .gif, NSImage(contentsOf: url) != nil {
      ClipboardHelper.copyImage(from: url)
    } else {
      let pb = NSPasteboard.general
      pb.clearContents()
      pb.writeObjects([url as NSURL])
    }
  }

  /// Rail entries only some builds have: the personal tools (MATTER_PERSONAL),
  /// added by the page above Compress. Empty in the tester build.
  struct ExtraToolDTO: Encodable {
    let tool: String
    let label: String
    let title: String
    let icon: String
  }

  #if MATTER_PERSONAL || DEBUG
  static let extraTools = [
    ExtraToolDTO(tool: "download-video", label: "Download Video", title: "Save a video from an Instagram, Pinterest or LinkedIn link", icon: "download"),
  ]
  #else
  static let extraTools: [ExtraToolDTO] = []
  #endif

  /// The Wall's Tools rail — the same entry points as the status bar menu.
  private func openTool(_ tool: String) -> HTTPResponse {
    switch tool {
    case "annotate": AnnotateManager.shared.openEmptyAnnotation()
    case "combine": CombineImagesCoordinator.shared.presentPicker()
    case "video": VideoEditorManager.shared.openEmptyEditor()
    case "edit-file": MediaOpenRouter.presentOpenPanel()
    case "studio": StudioWindowController.shared.show()
    case "camera-studio": CameraStudioWindowController.shared.show()
    case "sound-studio": SoundStudioWindowController.shared.show()
    case "video-producer": VideoProducerLauncher.open()
    case "video-library": VideoProducerLauncher.open(path: "/motions")
    case "compress-pdf": PDFCompressorWindowController.shared.show()
    case "history": HistoryFloatingManager.shared.toggle()
    #if MATTER_PERSONAL || DEBUG
    case "download-video": VideoDownloaderWindowController.shared.show()
    #endif
    default: return .notFound()
    }
    return .json(OKDTO())
  }

  /// One image copies as image data, like the detail view's Copy; several
  /// items copy as files, which Finder, chat apps and terminals all accept.
  private func copyToClipboard(ids: [String]) {
    if ids.count == 1 { copyToClipboard(id: ids[0]); return }
    let urls = ids.compactMap { fileURL(forAsset: $0) }
    guard !urls.isEmpty else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects(urls as [NSURL])
  }

  /// A PDF, or one or more images: the Compress window takes either.
  private func chooseToCompress() -> HTTPResponse {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf] + WordDocumentConverter.types + CompressionSession.imageTypes
    panel.allowsMultipleSelection = true
    panel.message = "Choose a PDF, a Word document, or one or more images."
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return .json(OKDTO()) }
    let error = PDFCompressorWindowController.load(panel.urls)
    if let error { return .json(ErrorDTO(error: error), status: 422) }
    return .json(OKDTO())
  }

  private func importViaPanel() async -> HTTPResponse {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.image, .movie] + AssetKind.documentTypes
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return .json(OKDTO()) }
    _ = await store.importFiles(panel.urls)
    return .json(OKDTO())
  }

  /// Drag-and-drop from the Wall: the browser only ever hands JS the file's
  /// bytes (never a filesystem path), so this writes them to a scratch file
  /// and imports that — the same path `NSOpenPanel` import already takes.
  private func importUpload(name: String?, body: Data) async -> HTTPResponse {
    guard !body.isEmpty else { return .badRequest("Empty upload") }
    let safeName = (name?.isEmpty == false ? name! : "upload").replacingOccurrences(of: "/", with: "-")
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: tempURL, withIntermediateDirectories: true)
      let fileURL = tempURL.appendingPathComponent(safeName)
      try body.write(to: fileURL)
      _ = await store.importFiles([fileURL])
      try? FileManager.default.removeItem(at: tempURL)
    } catch {
      return .json(ErrorDTO(error: error.localizedDescription), status: 500)
    }
    return .json(OKDTO())
  }

  private func aiStatus() -> HTTPResponse {
    switch AIModelManager.shared.state {
    case .disabled: return .json(AIStatusDTO(state: "disabled", detail: nil))
    case .notInstalled: return .json(AIStatusDTO(state: "notInstalled", detail: AIModelManager.shared.installationInstructions))
    case .installed: return .json(AIStatusDTO(state: "installed", detail: nil))
    case .unavailable(let reason): return .json(AIStatusDTO(state: "unavailable", detail: reason))
    }
  }

  // MARK: - Static assets (the web UI itself)

  private func serveAsset(named name: String, ext: String, contentType: String) -> HTTPResponse {
    guard let url = Self.bundledWebAsset(named: name, ext: ext), let data = try? Data(contentsOf: url) else {
      return .text("Missing bundled asset: \(name).\(ext)", status: 500)
    }
    return HTTPResponse(status: 200, headers: ["Content-Type": contentType], body: data)
  }

  private static func bundledWebAsset(named name: String, ext: String) -> URL? {
    if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "WebUI") { return url }
    if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "WebUI/fonts") { return url }
    if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
    guard let resourceURL = Bundle.main.resourceURL,
          let enumerator = FileManager.default.enumerator(at: resourceURL, includingPropertiesForKeys: nil)
    else { return nil }
    let target = "\(name).\(ext)"
    for entry in enumerator {
      if let fileURL = entry as? URL, fileURL.lastPathComponent == target { return fileURL }
    }
    return nil
  }

  // MARK: - Media (originals + thumbnails), with single-Range support for smooth video seeking

  private func serveMedia(id: String, thumbnail: Bool, rangeHeader: String?) -> HTTPResponse {
    guard let location = store.location, let detail = try? store.assetDetail(id: id) else { return .notFound() }
    let relativePath = thumbnail ? (detail.asset.thumbnailRelativePath ?? detail.asset.storedRelativePath) : detail.asset.storedRelativePath
    let url = location.url(forRelativePath: relativePath)
    return Self.serveFile(at: url, rangeHeader: rangeHeader)
  }

  private static func serveFile(at url: URL, rangeHeader: String?) -> HTTPResponse {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let totalSize = (attrs[.size] as? NSNumber)?.intValue,
          let handle = try? FileHandle(forReadingFrom: url)
    else { return .notFound() }
    defer { try? handle.close() }

    let contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    var headers = ["Content-Type": contentType, "Accept-Ranges": "bytes"]

    if let rangeHeader, let range = parseRange(rangeHeader, totalSize: totalSize) {
      let length = range.upperBound - range.lowerBound + 1
      try? handle.seek(toOffset: UInt64(range.lowerBound))
      // `read(upToCount:)` is itself `throws -> Data?`; `try?` adds a second
      // layer of Optional, so flatten before falling back to empty data.
      let data = (try? handle.read(upToCount: length)).flatMap { $0 } ?? Data()
      headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(totalSize)"
      return HTTPResponse(status: 206, headers: headers, body: data)
    }

    guard let data = try? Data(contentsOf: url) else { return .notFound() }
    return HTTPResponse(status: 200, headers: headers, body: data)
  }

  /// Only single-range `bytes=START-END` / `bytes=START-` — the only forms a
  /// same-machine <video> element actually issues.
  private static func parseRange(_ header: String, totalSize: Int) -> ClosedRange<Int>? {
    guard header.hasPrefix("bytes=") else { return nil }
    let spec = header.dropFirst("bytes=".count)
    let bounds = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard let startText = bounds.first, let start = Int(startText) else { return nil }
    let end: Int
    if bounds.count > 1, let endText = Int(bounds[1]) {
      end = min(endText, totalSize - 1)
    } else {
      end = totalSize - 1
    }
    guard start >= 0, start <= end, end < totalSize else { return nil }
    return start...end
  }

  // MARK: - JSON body helpers

  private func decode<T: Decodable>(_ data: Data) -> T? {
    try? JSONDecoder().decode(T.self, from: data)
  }

  private func decode<T: Decodable>(_ data: Data, key: String) -> T? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return object[key] as? T
  }
}
