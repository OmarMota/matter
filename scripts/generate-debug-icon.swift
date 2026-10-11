// Renders Matter Debug's app icon: the mark in black on the icon's own
// construction grid (keylines, diagonals, circles), so the build where new
// features are tried reads as the wireframe of the app.
//
// The tile is the release icon's own (Apple's template shape and shadow,
// from AppIcon.appiconset) with its inside redrawn: an icon of any other
// shape — keylines running past the tile, say — is shrunk by macOS into a
// grey container.
// Usage: swift scripts/generate-debug-icon.swift Matter/Resources/Assets.xcassets
import AppKit

func gray(_ w: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: w, green: w, blue: w, alpha: a) }

func context(_ size: Int) -> CGContext {
  CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func render(size: Int, release: URL) -> Data {
  let s = CGFloat(size), k = s / 1024
  let ctx = context(size)

  // macOS icon grid: an 824 pt tile centred in 1024. The drawing fills the
  // whole canvas; the release tile cuts it to shape below.
  let tile = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
  ctx.setFillColor(gray(0.95)); ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

  // Below 64 px the grid is only noise: the tile and the mark are enough.
  if size >= 64 {
    let hairline = max(1, 2.2 * k)
    ctx.setStrokeColor(gray(0, size >= 256 ? 0.55 : 0.4)); ctx.setLineWidth(hairline)
    let over = 60 * k // past the tile, which cuts them at its edge
    let c = tile.midX
    // Keylines: the margin, the thirds and the centre, both ways.
    for inset in [0.065, 0.312, 0.5, 0.688, 0.935] {
      let p = tile.minX + tile.width * inset
      ctx.move(to: CGPoint(x: p, y: tile.minY - over)); ctx.addLine(to: CGPoint(x: p, y: tile.maxY + over))
      ctx.move(to: CGPoint(x: tile.minX - over, y: p)); ctx.addLine(to: CGPoint(x: tile.maxX + over, y: p))
    }
    ctx.move(to: CGPoint(x: tile.minX - over, y: tile.minY - over)); ctx.addLine(to: CGPoint(x: tile.maxX + over, y: tile.maxY + over))
    ctx.move(to: CGPoint(x: tile.minX - over, y: tile.maxY + over)); ctx.addLine(to: CGPoint(x: tile.maxX + over, y: tile.minY - over))
    for radius in [0.435, 0.266] {
      let r = tile.width * radius
      ctx.addEllipse(in: CGRect(x: c - r, y: c - r, width: r * 2, height: r * 2))
    }
    ctx.strokePath()
  }
  // The mark (brand/mark.svg, 540 × 270), as wide as on the release icon.
  let width = 544 * k, unit = width / 540
  let origin = CGPoint(x: tile.midX - width / 2, y: tile.midY + 135 * unit)
  let points: [(CGFloat, CGFloat)] = [(0, 0), (241, 0), (270, 95), (299, 0), (540, 0), (540, 270), (299, 270), (299, 231), (270, 270), (241, 231), (241, 270), (0, 270)]
  for (i, p) in points.enumerated() {
    let point = CGPoint(x: origin.x + p.0 * unit, y: origin.y - p.1 * unit) // the SVG's y runs down
    if i == 0 { ctx.move(to: point) } else { ctx.addLine(to: point) }
  }
  ctx.closePath(); ctx.setFillColor(gray(0)); ctx.fillPath()

  // The release icon, with every fully opaque pixel (the inside of its tile)
  // replaced by the drawing; its soft edge and shadow stay, as the outline.
  let base = context(size)
  guard let source = NSImage(contentsOf: release)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Missing release icon: \(release.path)")
  }
  base.interpolationQuality = .high
  base.draw(source, in: CGRect(x: 0, y: 0, width: s, height: s))
  let out = base.data!.assumingMemoryBound(to: UInt8.self), drawn = ctx.data!.assumingMemoryBound(to: UInt8.self)
  for i in stride(from: 0, to: size * size * 4, by: 4) where out[i + 3] == 255 {
    for c in 0..<3 { out[i + c] = drawn[i + c] }
  }
  return NSBitmapImageRep(cgImage: base.makeImage()!).representation(using: .png, properties: [:])!
}

let assets = URL(fileURLWithPath: CommandLine.arguments[1])
let set = assets.appendingPathComponent("AppIconDebug.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let name = "MatterDebugIcon-macOS-\(points)x\(points)@\(scale)x.png"
    let release = assets.appendingPathComponent("AppIcon.appiconset/MatterIcon-macOS-\(points)x\(points)@\(scale)x.png")
    try render(size: points * scale, release: release).write(to: set.appendingPathComponent(name))
    images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
  }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: set.appendingPathComponent("Contents.json"))
print("Wrote \(set.path)")
