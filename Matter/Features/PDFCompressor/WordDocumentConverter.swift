//
//  WordDocumentConverter.swift
//  Matter
//
//  Word (.docx, .doc) → PDF with macOS alone, no Office or LibreOffice.
//  AppKit reads Word documents into an attributed string, but loses the
//  header and footer, list markers and pictures; for a .docx this fills
//  those gaps by reading the package itself:
//    • fonts Office has and the Mac doesn't are swapped for a close one,
//      and fonts embedded in the file are registered for this process;
//    • list markers (a), 1., •) are written into the text before import;
//    • pictures become tokens before import and attachments after;
//    • the header and footer are read as documents of their own and drawn
//      on every page.
//  The body is then laid out page by page at the document's paper size and
//  margins. Tables, columns, floating pictures and footnotes are not handled.
//

import AppKit
import CoreText
import UniformTypeIdentifiers

nonisolated enum WordDocumentConverter {
  struct Output {
    let url: URL
    /// Fonts the document asks for that this Mac doesn't have, and what was used instead.
    let substitutions: [(from: String, to: String)]
  }

  enum Failure: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
      switch self { case .unreadable(let detail): detail }
    }
  }

  static let types: [UTType] = [
    UTType("org.openxmlformats.wordprocessingml.document"),
    UTType("com.microsoft.word.doc"),
  ].compactMap { $0 }

  static func canConvert(_ url: URL) -> Bool {
    ["docx", "doc"].contains(url.pathExtension.lowercased())
  }

  /// Office fonts macOS doesn't ship, and the closest one it does.
  private static let substitutes: [String: String] = [
    "Calibri": "Helvetica Neue", "Calibri Light": "Helvetica Neue", "Aptos": "Helvetica Neue",
    "Segoe UI": "Helvetica Neue", "Arial Nova": "Arial", "Cambria": "Georgia", "Constantia": "Georgia",
    "Consolas": "Menlo", "Century Gothic": "Futura",
  ]

  // MARK: - Convert

  static func convert(_ source: URL, to output: URL) throws -> Output {
    if source.pathExtension.lowercased() == "doc" {
      var attributes: NSDictionary?
      let body = try read(source, type: .docFormat, attributes: &attributes)
      try render(Document(body: body, header: nil, footer: nil, layout: PageLayout(attributes)), to: output)
      return Output(url: output, substitutions: [])
    }

    let work = FileManager.default.temporaryDirectory
      .appendingPathComponent("MatterWordToPDF-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let package = work.appendingPathComponent("package", isDirectory: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    guard run("/usr/bin/unzip", ["-q", source.path, "-d", package.path]),
          FileManager.default.fileExists(atPath: package.appendingPathComponent("word/document.xml").path)
    else { throw Failure.unreadable("Not a Word package (password-protected or damaged).") }

    var docx = DocxPackage(root: package, work: work)
    let substitutions = try docx.prepare()
    try render(try docx.document(), to: output)
    return Output(url: output, substitutions: substitutions)
  }

  private static func read(_ url: URL, type: NSAttributedString.DocumentType, attributes: inout NSDictionary?) throws -> NSAttributedString {
    do {
      return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: &attributes)
    } catch {
      throw Failure.unreadable(error.localizedDescription)
    }
  }

  @discardableResult
  fileprivate static func run(_ tool: String, _ arguments: [String], in directory: URL? = nil) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    if let directory { process.currentDirectoryURL = directory }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  // MARK: - Layout

  fileprivate struct PageLayout {
    var paper = NSSize(width: 612, height: 792)
    var top: CGFloat = 72, bottom: CGFloat = 72, left: CGFloat = 72, right: CGFloat = 72
    var headerDistance: CGFloat = 36, footerDistance: CGFloat = 36

    init(_ attributes: NSDictionary?) {
      guard let attributes else { return }
      if let size = (attributes[NSAttributedString.DocumentAttributeKey.paperSize] as? NSValue)?.sizeValue,
         size.width > 0, size.height > 0 { paper = size }
      func margin(_ key: NSAttributedString.DocumentAttributeKey) -> CGFloat? {
        (attributes[key] as? NSNumber).map { CGFloat($0.doubleValue) }
      }
      top = margin(.topMargin) ?? top
      bottom = margin(.bottomMargin) ?? bottom
      left = margin(.leftMargin) ?? left
      right = margin(.rightMargin) ?? right
    }

    var textWidth: CGFloat { paper.width - left - right }
  }

  fileprivate struct Document {
    let body: NSAttributedString
    let header: NSAttributedString?
    let footer: NSAttributedString?
    let layout: PageLayout
  }

  private static func render(_ document: Document, to output: URL) throws {
    let layout = document.layout
    // The storage is returned too: a layout manager doesn't keep its storage alive.
    func textSystem(_ string: NSAttributedString) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
      let storage = NSTextStorage(attributedString: string)
      let manager = NSLayoutManager()
      storage.addLayoutManager(manager)
      let container = NSTextContainer(size: NSSize(width: layout.textWidth, height: .greatestFiniteMagnitude))
      container.lineFragmentPadding = 0
      manager.addTextContainer(container)
      manager.ensureLayout(for: container)
      return (storage, manager, container)
    }
    let header = document.header.map(textSystem)
    let footer = document.footer.map(textSystem)
    func height(of system: (NSTextStorage, NSLayoutManager, NSTextContainer)) -> CGFloat {
      ceil(system.1.usedRect(for: system.2).height)
    }

    // Like Word: a header or footer taller than its margin pushes the body in.
    let headerHeight = header.map(height) ?? 0
    let footerHeight = footer.map(height) ?? 0
    let bodyTop = max(layout.top, layout.headerDistance + headerHeight)
    let bodyBottom = max(layout.bottom, layout.footerDistance + footerHeight)
    let bodyHeight = layout.paper.height - bodyTop - bodyBottom
    guard bodyHeight > 72, layout.textWidth > 72 else { throw Failure.unreadable("The page has no room for text.") }

    let storage = NSTextStorage(attributedString: document.body)
    let manager = NSLayoutManager()
    storage.addLayoutManager(manager)
    var containers: [NSTextContainer] = []
    repeat {
      let container = NSTextContainer(size: NSSize(width: layout.textWidth, height: bodyHeight))
      container.lineFragmentPadding = 0
      manager.addTextContainer(container)
      containers.append(container)
      manager.ensureLayout(for: container)
    } while NSMaxRange(manager.glyphRange(for: containers.last!)) < manager.numberOfGlyphs && containers.count < 2000

    var mediaBox = CGRect(origin: .zero, size: layout.paper)
    guard let context = CGContext(output as CFURL, mediaBox: &mediaBox, nil) else {
      throw Failure.unreadable("Couldn't write the PDF.")
    }
    func draw(_ system: (NSTextStorage, NSLayoutManager, NSTextContainer), at y: CGFloat) {
      let range = system.1.glyphRange(for: system.2)
      system.1.drawBackground(forGlyphRange: range, at: NSPoint(x: layout.left, y: y))
      system.1.drawGlyphs(forGlyphRange: range, at: NSPoint(x: layout.left, y: y))
    }

    let previous = NSGraphicsContext.current
    defer { NSGraphicsContext.current = previous }
    for container in containers {
      context.beginPDFPage(nil)
      context.saveGState()
      context.translateBy(x: 0, y: layout.paper.height)
      context.scaleBy(x: 1, y: -1)
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      if let header { draw(header, at: layout.headerDistance) }
      if let footer { draw(footer, at: layout.paper.height - layout.footerDistance - footerHeight) }
      let range = manager.glyphRange(for: container)
      manager.drawBackground(forGlyphRange: range, at: NSPoint(x: layout.left, y: bodyTop))
      manager.drawGlyphs(forGlyphRange: range, at: NSPoint(x: layout.left, y: bodyTop))
      context.restoreGState()
      context.endPDFPage()
    }
    context.closePDF()
  }

  // MARK: - .docx package

  private struct Picture {
    let relationship: String
    let size: NSSize
    let crop: (left: Double, top: Double, right: Double, bottom: Double)
  }

  private struct DocxPackage {
    let root: URL
    let work: URL
    var pictures: [Picture] = []
    var numbering = Numbering(xml: "")

    init(root: URL, work: URL) {
      self.root = root
      self.work = work
    }

    var word: URL { root.appendingPathComponent("word", isDirectory: true) }

    /// Registers embedded fonts and swaps missing Office fonts in every part.
    mutating func prepare() throws -> [(from: String, to: String)] {
      let fonts = word.appendingPathComponent("fonts", isDirectory: true)
      for font in (try? FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil)) ?? []
      where ["ttf", "otf"].contains(font.pathExtension.lowercased()) {
        CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
      }

      let installed = Set(NSFontManager.shared.availableFontFamilies)
      let missing = WordDocumentConverter.substitutes.filter { !installed.contains($0.key) && installed.contains($0.value) }
      var used = Set<String>()
      for name in try FileManager.default.contentsOfDirectory(atPath: word.path) where name.hasSuffix(".xml") {
        let url = word.appendingPathComponent(name)
        var xml = try String(contentsOf: url, encoding: .utf8)
        for (from, to) in missing where xml.contains("\"\(from)\"") {
          xml = xml.replacingOccurrences(of: "\"\(from)\"", with: "\"\(to)\"")
          if name != "fontTable.xml" && name != "theme1.xml" { used.insert(from) }
        }
        try xml.write(to: url, atomically: true, encoding: .utf8)
      }
      numbering = Numbering(xml: (try? String(contentsOf: word.appendingPathComponent("numbering.xml"), encoding: .utf8)) ?? "")
      return used.sorted().map { ($0, missing[$0]!) }
    }

    mutating func document() throws -> Document {
      let documentURL = word.appendingPathComponent("document.xml")
      let relationshipsURL = word.appendingPathComponent("_rels/document.xml.rels")
      let documentXML = try String(contentsOf: documentURL, encoding: .utf8)
      let relationships = (try? String(contentsOf: relationshipsURL, encoding: .utf8)) ?? ""

      try tokenizePictures(numbering.addMarkers(to: documentXML)).write(to: documentURL, atomically: true, encoding: .utf8)
      var attributes: NSDictionary?
      let body = placePictures(in: try readPackage(root, attributes: &attributes), relationships: relationships)

      var layout = PageLayout(attributes)
      if let header = Self.twips("header", inTag: "pgMar", of: documentXML) { layout.headerDistance = header }
      if let footer = Self.twips("footer", inTag: "pgMar", of: documentXML) { layout.footerDistance = footer }

      return Document(
        body: body,
        header: try part("header", documentXML: documentXML, relationships: relationships),
        footer: try part("footer", documentXML: documentXML, relationships: relationships),
        layout: layout
      )
    }

    private func readPackage(_ directory: URL, attributes: inout NSDictionary?) throws -> NSAttributedString {
      let zip = work.appendingPathComponent("\(UUID().uuidString).docx")
      guard WordDocumentConverter.run("/usr/bin/zip", ["-q", "-r", "-X", zip.path, "."], in: directory) else {
        throw Failure.unreadable("Couldn't repackage the document.")
      }
      return try WordDocumentConverter.read(zip, type: .officeOpenXML, attributes: &attributes)
    }

    /// The default header or footer, read as a document of its own: a copy of
    /// the package whose body is the part's paragraphs, with the part's
    /// relationships (its pictures) added under ids that can't clash.
    private mutating func part(_ kind: String, documentXML: String, relationships: String) throws -> NSAttributedString? {
      let references = Self.matches("<w:\(kind)Reference ([^>]*)/?>", in: documentXML).map { $0[1] }
      guard let reference = references.first(where: { $0.contains("w:type=\"default\"") }) ?? references.first,
            let id = Self.matches("r:id=\"([^\"]+)\"", in: reference).first?[1],
            let target = Self.matches("<Relationship [^>]*Id=\"\(id)\"[^>]*Target=\"([^\"]+)\"", in: relationships).first?[1]
              ?? Self.matches("<Relationship [^>]*Target=\"([^\"]+)\"[^>]*Id=\"\(id)\"", in: relationships).first?[1],
            let partXML = try? String(contentsOf: word.appendingPathComponent(target), encoding: .utf8)
      else { return nil }

      let rootTag = kind == "header" ? "w:hdr" : "w:ftr"
      guard let open = partXML.range(of: "<\(rootTag)( [^>]*)?>", options: .regularExpression),
            let close = partXML.range(of: "</\(rootTag)>", options: .backwards)
      else { return nil }
      let opening = String(partXML[..<open.upperBound]).replacingOccurrences(of: "<\(rootTag)", with: "<w:document")
      var body = opening + "<w:body>" + partXML[open.upperBound..<close.lowerBound] + "</w:body></w:document>"
      guard body.contains("<w:t") || body.contains("<w:drawing") else { return nil }

      var merged = relationships
      let partRelationships = word.appendingPathComponent("_rels/\((target as NSString).lastPathComponent).rels")
      if let extra = try? String(contentsOf: partRelationships, encoding: .utf8) {
        for entry in Self.matches("<Relationship [^>]*/>", in: extra).map({ $0[0] }) {
          guard let old = Self.matches("Id=\"([^\"]+)\"", in: entry).first?[1] else { continue }
          let new = "rIdMatter\(kind)\(old)"
          merged = merged.replacingOccurrences(of: "</Relationships>", with: entry.replacingOccurrences(of: "Id=\"\(old)\"", with: "Id=\"\(new)\"") + "</Relationships>")
          body = body.replacingOccurrences(of: "r:embed=\"\(old)\"", with: "r:embed=\"\(new)\"")
            .replacingOccurrences(of: "r:id=\"\(old)\"", with: "r:id=\"\(new)\"")
        }
      }

      let directory = work.appendingPathComponent(kind, isDirectory: true)
      try FileManager.default.copyItem(at: root, to: directory)
      let partWord = directory.appendingPathComponent("word", isDirectory: true)
      try tokenizePictures(numbering.addMarkers(to: body)).write(to: partWord.appendingPathComponent("document.xml"), atomically: true, encoding: .utf8)
      try merged.write(to: partWord.appendingPathComponent("_rels/document.xml.rels"), atomically: true, encoding: .utf8)
      var ignored: NSDictionary?
      let string = placePictures(in: try readPackage(directory, attributes: &ignored), relationships: merged)
      return string.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : string
    }

    // MARK: Pictures

    /// Inline DrawingML pictures → a text token the importer keeps.
    private mutating func tokenizePictures(_ xml: String) -> String {
      Self.replacing("<w:drawing>(.*?)</w:drawing>", in: xml) { groups in
        let inner = groups[1]
        guard let relationship = Self.matches("r:embed=\"([^\"]+)\"", in: inner).first?[1],
              let extent = Self.matches("<wp:extent cx=\"(\\d+)\" cy=\"(\\d+)\"", in: inner).first,
              let cx = Double(extent[1]), let cy = Double(extent[2]), cx > 0, cy > 0
        else { return "" }
        var crop = (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0)
        if let source = Self.matches("<a:srcRect([^>]*)/>", in: inner).first?[1] {
          func edge(_ key: String) -> Double { (Self.matches(" \(key)=\"(-?\\d+)\"", in: source).first.flatMap { Double($0[1]) } ?? 0) / 100_000 }
          crop = (edge("l"), edge("t"), edge("r"), edge("b"))
        }
        pictures.append(Picture(relationship: relationship, size: NSSize(width: cx / 12_700, height: cy / 12_700), crop: crop))
        return "<w:t>\u{27E6}MATTERPIC\(pictures.count - 1)\u{27E7}</w:t>"
      }
    }

    /// Tokens → the pictures, cropped and sized as in the document.
    private func placePictures(in string: NSAttributedString, relationships: String) -> NSAttributedString {
      let result = NSMutableAttributedString(attributedString: string)
      let pattern = try! NSRegularExpression(pattern: "\u{27E6}MATTERPIC(\\d+)\u{27E7}")
      for match in pattern.matches(in: result.string, range: NSRange(location: 0, length: result.length)).reversed() {
        let index = Int((result.string as NSString).substring(with: match.range(at: 1))) ?? -1
        guard pictures.indices.contains(index) else { continue }
        let picture = pictures[index]
        guard let target = Self.matches("<Relationship [^>]*Id=\"\(picture.relationship)\"[^>]*Target=\"([^\"]+)\"", in: relationships).first?[1]
                ?? Self.matches("<Relationship [^>]*Target=\"([^\"]+)\"[^>]*Id=\"\(picture.relationship)\"", in: relationships).first?[1],
              let image = NSImage(contentsOf: word.appendingPathComponent(target)),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { result.deleteCharacters(in: match.range); continue }

        let width = Double(cg.width), height = Double(cg.height)
        let crop = CGRect(
          x: width * picture.crop.left, y: height * picture.crop.top,
          width: width * (1 - picture.crop.left - picture.crop.right),
          height: height * (1 - picture.crop.top - picture.crop.bottom)
        ).integral
        let attachment = NSTextAttachment()
        attachment.image = NSImage(cgImage: cg.cropping(to: crop) ?? cg, size: picture.size)
        attachment.bounds = CGRect(origin: .zero, size: picture.size)
        let piece = NSMutableAttributedString(attachment: attachment)
        if let style = result.attribute(.paragraphStyle, at: match.range.location, effectiveRange: nil) {
          piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
        }
        result.replaceCharacters(in: match.range, with: piece)
      }
      return result
    }

    // MARK: XML helpers

    static func twips(_ attribute: String, inTag tag: String, of xml: String) -> CGFloat? {
      guard let element = matches("<w:\(tag) [^>]*>", in: xml).first?[0],
            let value = matches("w:\(attribute)=\"(\\d+)\"", in: element).first.flatMap({ Double($0[1]) })
      else { return nil }
      return CGFloat(value / 20)
    }

    static func matches(_ pattern: String, in string: String) -> [[String]] {
      guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
      return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { match in
        (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? "" }
      }
    }

    static func replacing(_ pattern: String, in string: String, with transform: ([String]) -> String) -> String {
      guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return string }
      var result = "", last = string.startIndex
      for match in regex.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
        guard let range = Range(match.range, in: string) else { continue }
        let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? "" }
        result += string[last..<range.lowerBound] + transform(groups)
        last = range.upperBound
      }
      return result + string[last...]
    }
  }

  // MARK: - Lists

  /// numbering.xml, enough to write each list paragraph's marker as text.
  private struct Numbering {
    struct Level { var format: String; var text: String; var start: Int }
    private var abstracts: [String: [Int: Level]] = [:]
    private var instances: [String: String] = [:]

    init(xml: String) {
      func value(_ tag: String, _ xml: String) -> String? { DocxPackage.matches("<w:\(tag) w:val=\"([^\"]*)\"", in: xml).first?[1] }
      for abstract in DocxPackage.matches("<w:abstractNum [^>]*w:abstractNumId=\"(\\d+)\"[^>]*>(.*?)</w:abstractNum>", in: xml) {
        var levels: [Int: Level] = [:]
        for level in DocxPackage.matches("<w:lvl w:ilvl=\"(\\d+)\"[^>]*>(.*?)</w:lvl>", in: abstract[2]) {
          guard let index = Int(level[1]) else { continue }
          levels[index] = Level(format: value("numFmt", level[2]) ?? "decimal", text: value("lvlText", level[2]) ?? "",
                                start: Int(value("start", level[2]) ?? "1") ?? 1)
        }
        abstracts[abstract[1]] = levels
      }
      for instance in DocxPackage.matches("<w:num w:numId=\"(\\d+)\"[^>]*>(.*?)</w:num>", in: xml) {
        instances[instance[1]] = value("abstractNumId", instance[2])
      }
    }

    /// Puts "a)\t", "1.\t", "•\t"… at the start of every list paragraph.
    func addMarkers(to xml: String) -> String {
      guard !abstracts.isEmpty else { return xml }
      var counters: [String: [Int: Int]] = [:]
      return DocxPackage.replacing("<w:p\\b[^>]*>(?:(?!</w:p>).)*?<w:numPr>(.*?)</w:numPr>.*?</w:pPr>", in: xml) { groups in
        let properties = groups[1]
        func value(_ tag: String) -> String? { DocxPackage.matches("<w:\(tag) w:val=\"([^\"]*)\"", in: properties).first?[1] }
        guard let id = value("numId"), id != "0", let abstract = instances[id], let levels = abstracts[abstract] else { return groups[0] }
        let depth = Int(value("ilvl") ?? "0") ?? 0
        guard let level = levels[depth], level.format != "none" else { return groups[0] }

        var count = counters[abstract] ?? [:]
        count[depth] = (count[depth] ?? level.start - 1) + 1
        for deeper in count.keys where deeper > depth { count[deeper] = nil }
        counters[abstract] = count

        var marker = level.text
        if level.format == "bullet" {
          // Symbol/Wingdings private-use bullets don't survive outside their font.
          if marker.isEmpty || marker.unicodeScalars.contains(where: { $0.value >= 0xE000 && $0.value <= 0xF8FF }) { marker = "•" }
        } else {
          for index in 0..<9 {
            let number = count[index] ?? levels[index]?.start ?? 1
            marker = marker.replacingOccurrences(of: "%\(index + 1)", with: Self.format(number, levels[index]?.format ?? "decimal"))
          }
        }
        let escaped = marker.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return groups[0] + "<w:r><w:t xml:space=\"preserve\">\(escaped)\t</w:t></w:r>"
      }
    }

    private static func format(_ number: Int, _ format: String) -> String {
      switch format {
      case "lowerLetter": letters(number)
      case "upperLetter": letters(number).uppercased()
      case "lowerRoman": roman(number)
      case "upperRoman": roman(number).uppercased()
      default: String(number)
      }
    }

    private static func letters(_ number: Int) -> String {
      let n = max(1, number)
      let letter = String(UnicodeScalar(UInt8(97 + (n - 1) % 26)))
      return String(repeating: letter, count: (n - 1) / 26 + 1)
    }

    private static func roman(_ number: Int) -> String {
      let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
                                    (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
      var n = max(1, number), result = ""
      for (value, symbol) in table { while n >= value { result += symbol; n -= value } }
      return result
    }
  }
}
