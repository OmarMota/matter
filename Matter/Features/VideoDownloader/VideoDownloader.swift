//
//  VideoDownloader.swift
//  Matter
//
//  Download Video: paste a link (Instagram, Pinterest, LinkedIn, X, TikTok,
//  YouTube…) and the video lands in ~/Downloads as an mp4, or only its sound
//  as mp3 or wav. The work is done by yt-dlp, kept in Application Support and
//  updated once a day; ffmpeg from Homebrew, when there is one, joins separate
//  audio and video and makes the sound files. What was saved stays listed
//  with its link (VideoDownloadHistory.swift).
//
//  Personal only: compiled when MATTER_PERSONAL is set (install-matter.sh)
//  or in Debug. The tester zip (package-friends.sh) is built without it and
//  checks that nothing of this file made it into the binary.
//

#if MATTER_PERSONAL || DEBUG

import AppKit
import Combine
import SwiftUI

// MARK: - yt-dlp

/// Finds, installs and updates the yt-dlp binary Matter runs.
enum VideoDownloaderTool {
  private static let releaseURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
  private static let lastUpdateKey = "videoDownloader.lastUpdate"

  static var binaryURL: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return support.appendingPathComponent("Matter/Tools/yt-dlp")
  }

  static var ffmpegURL: URL? {
    ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
      .map(URL.init(fileURLWithPath:))
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  /// The binary, downloaded the first time and updated at most once a day
  /// (sites change often, and an old yt-dlp stops working within weeks).
  static func prepare(status: @MainActor (String) -> Void) async throws -> URL {
    let binary = binaryURL
    if !FileManager.default.isExecutableFile(atPath: binary.path) {
      status("Installing yt-dlp…")
      try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
      let (temp, response) = try await URLSession.shared.download(from: releaseURL)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw DownloadError("Couldn't download yt-dlp from GitHub.")
      }
      try? FileManager.default.removeItem(at: binary)
      try FileManager.default.moveItem(at: temp, to: binary)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
      UserDefaults.standard.set(Date(), forKey: lastUpdateKey)
    } else if let last = UserDefaults.standard.object(forKey: lastUpdateKey) as? Date,
              Date().timeIntervalSince(last) < 24 * 3600 {
      // Checked today.
    } else {
      status("Updating yt-dlp…")
      _ = try? await run(binary, ["--update"])
      UserDefaults.standard.set(Date(), forKey: lastUpdateKey)
    }
    return binary
  }

  /// Runs a short command and returns its output.
  private static func run(_ executable: URL, _ arguments: [String]) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      let process = Process()
      let pipe = Pipe()
      process.executableURL = executable
      process.arguments = arguments
      process.standardOutput = pipe
      process.standardError = pipe
      process.terminationHandler = { _ in
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        continuation.resume(returning: String(decoding: data, as: UTF8.self))
      }
      do { try process.run() } catch { continuation.resume(throwing: error) }
    }
  }
}

// MARK: - LinkedIn

/// LinkedIn sends visitors who aren't signed in to a sign-up page, and the
/// signed-in feed is drawn by JavaScript, so yt-dlp finds no video in either
/// ("Unable to extract video", November 2026). The post's embed page, which
/// LinkedIn serves to anyone, still lists its mp4 files: Matter reads it and
/// hands yt-dlp the file itself.
enum LinkedInVideo {
  struct Found {
    let file: URL
    let title: String?
    let id: String
  }

  static func find(for link: URL) async -> Found? {
    var link = link
    // Shared posts come as lnkd.in short links: the first redirect is the post.
    if link.host?.lowercased() == "lnkd.in" {
      guard let target = await redirect(of: link) else { return nil }
      link = target
    }
    guard let host = link.host?.lowercased(), host == "linkedin.com" || host.hasSuffix(".linkedin.com") else { return nil }
    let text = link.absoluteString.removingPercentEncoding ?? link.absoluteString
    // Posts are numbered with 19 digits, in feed/update/urn:li:…:ID and in
    // /posts/…-activity-ID-… links alike.
    var ids: [String] = []
    for match in text.matches(of: /\d+/) where match.output.count == 19 && !ids.contains(String(match.output)) {
      ids.append(String(match.output))
    }
    for id in ids {
      for kind in ["ugcPost", "activity", "share"] {
        guard let embed = URL(string: "https://www.linkedin.com/embed/feed/update/urn:li:\(kind):\(id)") else { continue }
        var request = URLRequest(url: embed)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let found = parse(String(decoding: data, as: UTF8.self), id: id)
        else { continue }
        return found
      }
    }
    return nil
  }

  /// Where a short link points, without following it further (the post itself
  /// would bounce to LinkedIn's sign-up page).
  private static func redirect(of link: URL) async -> URL? {
    var request = URLRequest(url: link)
    request.httpMethod = "HEAD"
    guard let (_, response) = try? await URLSession.shared.data(for: request, delegate: StopAtRedirect()),
          let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location")
    else { return nil }
    return URL(string: location, relativeTo: link)?.absoluteURL
  }

  private struct Source: Decodable {
    let src: String
    let bitrate: Int?
    enum CodingKeys: String, CodingKey {
      case src
      case bitrate = "data-bitrate"
    }
  }

  private static func parse(_ page: String, id: String) -> Found? {
    guard let attribute = page.firstMatch(of: /data-sources="([^"]+)"/)?.output.1,
          let sources = try? JSONDecoder().decode([Source].self, from: Data(unescape(String(attribute)).utf8)),
          let best = sources.max(by: { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) }),
          let file = URL(string: best.src)
    else { return nil }
    // og:title is "Post text… | Author | 63 comments": the post's first words.
    let title = page.firstMatch(of: /property="og:title" content="([^"]*)"/)
      .map { unescape(String($0.output.1)) }
      .flatMap { $0.components(separatedBy: " | ").first }
      .map {
        $0.replacingOccurrences(of: "\u{FEFF}", with: "")
          .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
          .trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
      }
      .flatMap { $0.isEmpty ? nil : $0 }
    return Found(file: file, title: title, id: id)
  }

  private static func unescape(_ text: String) -> String {
    var text = text
    for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    return text
  }
}

/// Hands back the redirect response instead of following it.
private final class StopAtRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

struct DownloadError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

// MARK: - Model

/// The browser yt-dlp borrows the login from, for posts that need one.
enum DownloadCookies: String, CaseIterable, Identifiable {
  case none, safari, dia

  var id: String { rawValue }

  var title: String {
    switch self {
    case .none: return "No login"
    case .safari: return "Safari"
    case .dia: return "Dia"
    }
  }
}

@MainActor
final class VideoDownloadModel: ObservableObject {
  enum Phase: Equatable {
    case idle
    case working(String)
    case done(URL)
    case failed(String)
  }

  @Published var link = ""
  @Published var cookies: DownloadCookies {
    didSet { UserDefaults.standard.set(cookies.rawValue, forKey: "videoDownloader.login") }
  }
  @Published private(set) var phase: Phase = .idle
  @Published private(set) var progress: Double?
  @Published private(set) var title: String?
  @Published var format: DownloadFormat {
    didSet { UserDefaults.standard.set(format.rawValue, forKey: "videoDownloader.format") }
  }
  let history = VideoDownloadHistory()
  /// The link and format of the download running now.
  private(set) var runningLink = ""
  private(set) var runningFormat = DownloadFormat.video

  private var process: Process?
  /// Dia's cookies for this download (DiaCookies.swift), deleted when it ends.
  private var cookiesFile: URL?
  private var lastLines: [String] = []
  /// A YouTube download tried without the login, to try again with it if
  /// YouTube asks to sign in.
  private var loginRetry: URL?

  static let destination = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

  init() {
    cookies = DownloadCookies(rawValue: UserDefaults.standard.string(forKey: "videoDownloader.login") ?? "") ?? .none
    format = DownloadFormat(rawValue: UserDefaults.standard.string(forKey: "videoDownloader.format") ?? "") ?? .video
  }

  var runningHost: String { URL(string: runningLink)?.host ?? runningLink }

  /// "Downloading… 62%" for the running row.
  var statusLine: String {
    guard case .working(let message) = phase else { return "" }
    return [runningHost, progress.map { "\(message.lowercased()) \(Int($0 * 100))%" } ?? message.lowercased()]
      .filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// "Download again as": that link, in that format.
  func download(_ link: String, as format: DownloadFormat) {
    guard !isWorking else { return }
    self.link = link
    self.format = format
    start()
  }

  var isWorking: Bool {
    if case .working = phase { return true }
    return false
  }

  /// Fills the field from the clipboard when it holds a web link.
  func pasteLinkFromClipboard() {
    guard link.isEmpty,
          let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
          let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    else { return }
    link = text
  }

  func start() {
    let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isWorking, let url = URL(string: link), url.scheme?.hasPrefix("http") == true else {
      phase = .failed("Paste a link that starts with https://")
      return
    }
    if format.isAudio && VideoDownloaderTool.ffmpegURL == nil {
      phase = .failed("MP3 and WAV are made by ffmpeg, which isn't installed. In Terminal: brew install ffmpeg, then try again. Video still works.")
      return
    }
    runningLink = link
    runningFormat = format
    progress = nil
    title = nil
    lastLines = []
    phase = .working("Starting…")
    Task {
      do {
        let binary = try await VideoDownloaderTool.prepare { [weak self] message in self?.phase = .working(message) }
        phase = .working("Reading the link…")
        if let linkedIn = await LinkedInVideo.find(for: url) {
          title = linkedIn.title
          try launch(binary, link: linkedIn.file.absoluteString, name: Self.fileName(linkedIn.title ?? "LinkedIn video", id: linkedIn.id), login: false)
          return
        }
        // YouTube serves signed-in visitors through clients yt-dlp can't
        // read without a JavaScript runtime, so a login makes public videos
        // fail: try without it first.
        if cookies != .none, Self.isYouTube(url) {
          loginRetry = binary
          try launch(binary, link: link, login: false)
          return
        }
        try await launchWithLogin(binary, link: link)
      } catch {
        removeCookiesFile()
        phase = .failed(error.localizedDescription)
      }
    }
  }

  private func launchWithLogin(_ binary: URL, link: String) async throws {
    if cookies == .dia {
      phase = .working("Reading the login from Dia…")
      cookiesFile = try await Task.detached { try DiaCookies.export(for: link) }.value
    }
    try launch(binary, link: link)
  }

  private static func isYouTube(_ url: URL) -> Bool {
    let host = url.host?.lowercased() ?? ""
    return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
  }

  func cancel() {
    loginRetry = nil
    process?.terminate()
  }

  /// An output template that names the file itself, for links whose title
  /// yt-dlp can't know (a bare mp4): "%" is yt-dlp's, "/" and ":" the Finder's.
  private static func fileName(_ title: String, id: String) -> String {
    let safe = String(title.prefix(80))
      .replacingOccurrences(of: "%", with: "%%")
      .replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: ":", with: "-")
    return "\(safe) [\(id)].%(ext)s"
  }

  /// An Instagram carousel mixes videos and photos, and yt-dlp stops at the
  /// first photo with "No video formats found" (December 2026). A link opened
  /// on one slide (?img_index=9) saves only that slide; otherwise every video
  /// is saved and the photos are skipped.
  private static func carouselArguments(for link: String) -> [String] {
    guard let components = URLComponents(string: link),
          let host = components.host?.lowercased(), host == "instagram.com" || host.hasSuffix(".instagram.com")
    else { return [] }
    if let index = components.queryItems?.first(where: { $0.name == "img_index" })?.value.flatMap(Int.init), index > 0 {
      return ["--playlist-items", String(index)]
    }
    return ["--ignore-errors"]
  }

  private func launch(_ binary: URL, link: String, name: String = "%(title).80B [%(id)s].%(ext)s", login: Bool = true) throws {
    var arguments = [
      "--newline", "--no-playlist", "--no-mtime", "--progress",
      "-P", Self.destination.path,
      "-o", name,
      "--progress-template", "download:MATTER_PROGRESS %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
      "--print", "before_dl:MATTER_TITLE %(title)s",
      "--print", "after_move:MATTER_FILE %(filepath)s",
    ]
    if format.isAudio, let ffmpeg = VideoDownloaderTool.ffmpegURL {
      arguments += ["--ffmpeg-location", ffmpeg.path, "-x", "--audio-format", format.rawValue, "--audio-quality", "0"]
    } else if let ffmpeg = VideoDownloaderTool.ffmpegURL {
      // H.264 first, so QuickTime and Video Producer play it.
      arguments += ["--ffmpeg-location", ffmpeg.path, "-S", "vcodec:h264,res,acodec:aac", "--merge-output-format", "mp4"]
    } else {
      arguments += ["-f", "b[ext=mp4]/b"]
    }
    arguments += Self.carouselArguments(for: link)
    if let cookiesFile {
      arguments += ["--cookies", cookiesFile.path]
    } else if login, cookies != .none {
      arguments += ["--cookies-from-browser", cookies.rawValue]
    }
    arguments.append(link)

    let process = Process()
    let pipe = Pipe()
    process.executableURL = binary
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let text = String(decoding: handle.availableData, as: UTF8.self)
      guard !text.isEmpty else { return }
      Task { @MainActor in self.read(text) }
    }
    process.terminationHandler = { process in
      pipe.fileHandleForReading.readabilityHandler = nil
      let status = process.terminationStatus
      let reason = process.terminationReason
      Task { @MainActor in self.finish(status: status, reason: reason) }
    }
    phase = .working("Reading the link…")
    try process.run()
    self.process = process
  }

  /// The files saved so far: a carousel saves one per video.
  private var pendingFiles: [URL] = []

  private func read(_ text: String) {
    for line in text.split(whereSeparator: \.isNewline).map(String.init) {
      if line.hasPrefix("MATTER_PROGRESS ") {
        let numbers = line.dropFirst(16).split(separator: " ").map { Double($0) }
        let done = numbers.first ?? nil
        let total = numbers.count > 1 ? (numbers[1] ?? (numbers.count > 2 ? numbers[2] : nil)) : nil
        if let done, let total, total > 0 { progress = min(1, done / total) }
        phase = .working("Downloading…")
      } else if line.hasPrefix("MATTER_TITLE ") {
        if title == nil { title = String(line.dropFirst(13)) }
      } else if line.hasPrefix("MATTER_FILE ") {
        pendingFiles.append(URL(fileURLWithPath: String(line.dropFirst(12))))
      } else {
        if line.contains("[Merger]") || line.contains("[VideoConvertor]") { phase = .working("Joining audio and video…") }
        if line.contains("[ExtractAudio]") { phase = .working("Making the \(runningFormat.badge)…") }
        lastLines = Array((lastLines + [line]).suffix(12))
      }
    }
  }

  private func finish(status: Int32, reason: Process.TerminationReason) {
    process = nil
    removeCookiesFile()
    let retry = loginRetry
    loginRetry = nil
    defer { pendingFiles = [] }
    if reason == .uncaughtSignal {
      phase = .idle
      progress = nil
      return
    }
    // With --ignore-errors a carousel ends with an error for its photos even
    // when its videos were saved.
    if status == 0 || !pendingFiles.isEmpty, let file = pendingFiles.last {
      for file in pendingFiles {
        history.add(link: runningLink, title: title, file: file, format: runningFormat)
      }
      phase = .done(file)
      link = ""
      return
    }
    let error = (lastLines.last { $0.hasPrefix("ERROR:") } ?? "").lowercased()
    if let retry, error.contains("sign in") || error.contains("login") || error.contains("cookies") {
      let link = runningLink
      lastLines = []
      progress = nil
      Task {
        do {
          try await launchWithLogin(retry, link: link)
        } catch {
          removeCookiesFile()
          phase = .failed(error.localizedDescription)
        }
      }
      return
    }
    phase = .failed(Self.explain(lastLines, cookies: cookies))
  }

  private func removeCookiesFile() {
    if let cookiesFile { try? FileManager.default.removeItem(at: cookiesFile) }
    cookiesFile = nil
  }

  /// yt-dlp's last error, with a hint for the usual causes.
  private static func explain(_ lines: [String], cookies: DownloadCookies) -> String {
    let error = lines.last { $0.hasPrefix("ERROR:") }.map { String($0.dropFirst(7)) } ?? lines.last ?? "The download failed."
    let lower = error.lowercased()
    if lower.contains("login") || lower.contains("cookie") || lower.contains("private") || lower.contains("rate-limit") {
      return cookies == .none
        ? "\(error)\n\nThis post needs a login: choose the browser you're signed in with and try again."
        : "\(error)\n\nCheck that you're signed in to the site in \(cookies.title). Safari also needs Full Disk Access for Matter."
    }
    // Pinterest is closing pins to visitors who aren't signed in (rolled out
    // in Italy in November 2026): yt-dlp then gets a 404 for the pin.
    if lower.contains("[pinterest]"), lower.contains("404"), cookies == .none {
      return "\(error)\n\nPinterest now shows pins only when you're signed in: choose the browser you use Pinterest in and try again."
    }
    if lower.contains("no video formats found") {
      return "\(error)\n\nThis post or slide is a photo: only videos can be saved."
    }
    if lower.contains("unsupported url") {
      return "\(error)\n\nThis site isn't supported, or the link isn't a post with a video."
    }
    return error
  }
}

// MARK: - View

struct VideoDownloaderView: View {
  @ObservedObject var model: VideoDownloadModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("LINK")
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(.white.opacity(0.45))
        .accessibilityHidden(true)

      HStack(spacing: 10) {
        TextField("Paste a link from Instagram, Pinterest, LinkedIn…", text: $model.link)
          .textFieldStyle(.plain)
          .font(.system(size: 14))
          .padding(.horizontal, 14)
          .frame(height: 38)
          .background(Capsule().fill(.white.opacity(0.06)))
          .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
          .onSubmit { model.start() }
          .disabled(model.isWorking)
          .accessibilityLabel("Link")

        formatPicker

        if model.isWorking {
          pill("Cancel", filled: false) { model.cancel() }
        } else {
          pill("Download", filled: true) { model.start() }
            .disabled(model.link.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }

      HStack(spacing: 8) {
        Text("Login from")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.55))
        Picker("", selection: $model.cookies) {
          ForEach(DownloadCookies.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(model.isWorking)
        Spacer()
        Button("Open Downloads") { NSWorkspace.shared.open(VideoDownloadModel.destination) }
          .buttonStyle(.plain)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.55))
      }

      status
        .frame(maxWidth: .infinity, alignment: .leading)

      DownloadHistoryList(history: model.history, model: model)
    }
    .padding(24)
    .frame(minWidth: 520, minHeight: 360)
    .background(Color.black)
    .preferredColorScheme(.dark)
    .onAppear { model.pasteLinkFromClipboard() }
  }

  /// Video, MP3 or WAV, next to the field.
  private var formatPicker: some View {
    HStack(spacing: 0) {
      ForEach(DownloadFormat.allCases) { format in
        let on = model.format == format
        Button { model.format = format } label: {
          Text(format.label)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white.opacity(on ? 1 : 0.65))
            .padding(.horizontal, 13)
            .frame(height: 30)
            .background(Capsule().fill(.white.opacity(on ? 0.16 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Capsule().fill(.white.opacity(0.06)))
    .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
    .disabled(model.isWorking)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("What to save")
  }

  @ViewBuilder private var status: some View {
    switch model.phase {
    case .idle, .working, .done:
      // The running download and the saved ones are in the list below.
      Text(model.format.hint)
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.38))
    case .failed(let message):
      ScrollView {
        Text(message)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.7))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 110)
    }
  }

  private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(filled ? .black : .white.opacity(0.85))
        .padding(.horizontal, 18)
        .frame(height: 38)
        .background(Capsule().fill(filled ? .white : .white.opacity(0.08)))
        .overlay(Capsule().strokeBorder(.white.opacity(filled ? 0 : 0.12)))
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Window

@MainActor
final class VideoDownloaderWindowController: NSWindowController, NSWindowDelegate {
  static let shared = VideoDownloaderWindowController()

  private let model = VideoDownloadModel()

  private init() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Download Video"
    window.backgroundColor = .black
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 720, height: 460)
    window.setFrameAutosaveName("MatterVideoDownloaderWindow")
    window.center()
    super.init(window: window)
    window.contentView = NSHostingView(rootView: VideoDownloaderView(model: model))
    window.delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    model.pasteLinkFromClipboard()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    WallToolHost.shared.toolWindowsChanged()
  }

  /// The same downloader inside the Wall: one model, so a download started
  /// in either place shows in both.
  var inlineView: VideoDownloaderView { VideoDownloaderView(model: model) }

  func pasteLinkFromClipboard() { model.pasteLinkFromClipboard() }

  func windowWillClose(_ notification: Notification) {
    NSApp.revertActivationPolicyToAccessoryIfNeeded()
    DispatchQueue.main.async { WallToolHost.shared.toolWindowsChanged() }
  }
}

#endif
