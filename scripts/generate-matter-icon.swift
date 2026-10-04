// Renders the Matter app icon (purple tile, white square) and the menu-bar glyph.
// Usage: swift scripts/generate-matter-icon.swift Matter/Resources/Assets.xcassets
import AppKit

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: CGFloat((h >> 16) & 0xff) / 255, green: CGFloat((h >> 8) & 0xff) / 255, blue: CGFloat(h & 0xff) / 255, alpha: a)
}

func render(size: Int, menubar: Bool) -> Data {
  let s = CGFloat(size)
  let cs = CGColorSpace(name: CGColorSpace.sRGB)!
  let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let k = s / 1024

  if menubar {
    // Template glyph: dashed frame around a solid rounded square.
    ctx.setFillColor(.black); ctx.setStrokeColor(.black)
    // MenuBarIconRenderer assumes the glyph fills 75.28% of the canvas.
    let frame = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.1236, dy: s * 0.1236)
    ctx.addPath(CGPath(roundedRect: frame, cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil))
    ctx.setLineWidth(max(1, s * 0.06)); ctx.setLineDash(phase: 0, lengths: [s * 0.1, s * 0.07]); ctx.strokePath()
    let inner = frame.insetBy(dx: s * 0.17, dy: s * 0.17)
    ctx.addPath(CGPath(roundedRect: inner, cornerWidth: s * 0.1, cornerHeight: s * 0.1, transform: nil)); ctx.fillPath()
  } else {
    // macOS icon grid: 824pt tile centred in 1024 with a soft drop shadow.
    let tile = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 28 * k, color: rgb(0x2a0a5e, 0.3))
    ctx.addPath(tilePath); ctx.setFillColor(rgb(0x7c3aed)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [rgb(0xa77bff), rgb(0x7c3aed), rgb(0x5b21b6)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
    // top sheen
    let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xffffff, 0.22), rgb(0xffffff, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.midY), options: [])
    ctx.restoreGState()
    // inner hairline
    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2 * k, dy: 2 * k), cornerWidth: 183 * k, cornerHeight: 183 * k, transform: nil))
    ctx.setStrokeColor(rgb(0xffffff, 0.25)); ctx.setLineWidth(3 * k); ctx.strokePath()

    // dashed capture frame
    let frame = tile.insetBy(dx: 150 * k, dy: 150 * k)
    ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 90 * k, cornerHeight: 90 * k, transform: nil))
    ctx.setStrokeColor(rgb(0xffffff, 0.55)); ctx.setLineWidth(6 * k)
    ctx.setLineDash(phase: 0, lengths: [16 * k, 14 * k]); ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])

    // the square
    let sq = tile.insetBy(dx: 238 * k, dy: 238 * k)
    let sqPath = CGPath(roundedRect: sq, cornerWidth: 70 * k, cornerHeight: 70 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * k), blur: 30 * k, color: rgb(0x2e1065, 0.5))
    ctx.addPath(sqPath); ctx.setFillColor(rgb(0xffffff)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(sqPath); ctx.clip()
    let fg = CGGradient(colorsSpace: cs, colors: [rgb(0xffffff), rgb(0xe4d8ff)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(fg, start: CGPoint(x: sq.minX, y: sq.maxY), end: CGPoint(x: sq.maxX, y: sq.minY), options: [])
    ctx.restoreGState()
  }
  let img = ctx.makeImage()!
  return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
for (pt, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
  try! render(size: pt * scale, menubar: false).write(to: URL(fileURLWithPath: "\(out)/AppIcon.appiconset/MatterIcon-macOS-\(pt)x\(pt)@\(scale)x.png"))
}
for (name, px) in [("icon.png", 18), ("icon 1.png", 36), ("icon 2.png", 54)] {
  try! render(size: px, menubar: true).write(to: URL(fileURLWithPath: "\(out)/MenubarIcon.imageset/\(name)"))
}
