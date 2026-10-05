//
//  CameraStudioChromaKey.swift
//  Matter
//
//  Green (or blue) screen keying as one color cube. For every RGB the cube
//  stores the foreground with its alpha, premultiplied:
//  - alpha comes from how far the pixel's chroma (Cb, Cr) is from the key's,
//    relative to the key's own chroma, so a darker or brighter patch of the
//    same screen still keys out;
//  - spill: the part of the chroma that points toward the key is removed,
//    keeping luminance, so the green cast on skin and hair goes grey instead.
//  A 64³ cube runs on the GPU at full resolution in well under a millisecond.
//

import CoreImage
import CoreImage.CIFilterBuiltins

nonisolated struct CameraStudioChromaKey: Equatable, Sendable {
  /// The screen's color, sRGB 0…1.
  var red: Double = 0.20
  var green: Double = 0.70
  var blue: Double = 0.30
  /// Chroma distance (relative to the key's) under which a pixel is fully
  /// screen. Higher removes more.
  var tolerance: Double = 0.45
  /// Width of the soft ramp above `tolerance`: the edge's softness.
  var softness: Double = 0.25
  /// 0…1, how much of the key's color cast is removed from the foreground.
  var spill: Double = 0.8

  static let cubeSize = 64

  /// The cube for CIColorCubeWithColorSpace (sRGB), RGBA float, premultiplied.
  func cubeData() -> Data {
    let n = Self.cubeSize
    let key = Self.chroma(red, green, blue)
    let keyLength = max(0.0001, (key.cb * key.cb + key.cr * key.cr).squareRoot())
    let kb = key.cb / keyLength, kr = key.cr / keyLength
    var values = [Float](repeating: 0, count: n * n * n * 4)
    var i = 0
    for bi in 0..<n {
      let b = Double(bi) / Double(n - 1)
      for gi in 0..<n {
        let g = Double(gi) / Double(n - 1)
        for ri in 0..<n {
          let r = Double(ri) / Double(n - 1)
          let c = Self.chroma(r, g, b)
          let distance = ((c.cb - key.cb) * (c.cb - key.cb) + (c.cr - key.cr) * (c.cr - key.cr)).squareRoot() / keyLength
          let alpha = Self.smoothstep(tolerance, tolerance + max(0.01, softness), distance)

          // Spill: drop the chroma component along the key direction.
          let along = max(0, c.cb * kb + c.cr * kr) * spill
          let cb = c.cb - kb * along, cr = c.cr - kr * along
          let rr = min(1, max(0, c.y + 1.5748 * cr))
          let bb = min(1, max(0, c.y + 1.8556 * cb))
          let gg = min(1, max(0, (c.y - 0.2126 * rr - 0.0722 * bb) / 0.7152))

          values[i] = Float(rr * alpha)
          values[i + 1] = Float(gg * alpha)
          values[i + 2] = Float(bb * alpha)
          values[i + 3] = Float(alpha)
          i += 4
        }
      }
    }
    return values.withUnsafeBufferPointer { Data(buffer: $0) }
  }

  /// The keyed foreground (premultiplied, transparent where the screen was).
  static func apply(cube: Data, to image: CIImage) -> CIImage {
    let filter = CIFilter.colorCubeWithColorSpace()
    filter.inputImage = image
    filter.cubeDimension = Float(cubeSize)
    filter.cubeData = cube
    filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    return filter.outputImage?.cropped(to: image.extent) ?? image
  }

  /// BT.709 luma and chroma.
  private static func chroma(_ r: Double, _ g: Double, _ b: Double) -> (y: Double, cb: Double, cr: Double) {
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    return (y, (b - y) / 1.8556, (r - y) / 1.5748)
  }

  private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3 - 2 * t)
  }
}
