//
//  MatterMark.swift
//  Matter
//
//  The Matter mark as geometry (brand/mark.js is the same rules for the
//  web). Two blocks and a joint: the joint is 0.2175 h wide, with a V cut
//  down to 0.353 h and, at the bottom, a slot 0.145 h tall with a tooth
//  hanging to the baseline. The width is free (only the blocks stretch);
//  under 28 px tall the tooth goes and the cuts open up so it still reads.
//

import CoreGraphics

nonisolated enum MatterMark {
  static let jointRatio: CGFloat = 36 / 165.5
  static let topRatio: CGFloat = 58.5 / 165.5
  static let slotRatio: CGFloat = 24 / 165.5
  /// Below this height in pixels the small cut is used.
  static let smallCutPixels: CGFloat = 28

  /// The mark filling `rect` (origin bottom-left, as in Core Graphics).
  /// `cuts` 1 is the mark, 0 a plain rectangle: the notches close in
  /// between, which is how the mark turns into the REC badge.
  /// `jointScale` widens the joint for tiny sizes (an optical correction,
  /// like ink traps in small type): the menu bar uses it so the M reads.
  static func path(in rect: CGRect, pixelHeight: CGFloat? = nil, cuts: CGFloat = 1, jointScale: CGFloat = 1) -> CGPath {
    let h = rect.height
    let small = (pixelHeight ?? h) < smallCutPixels
    let n = (small ? max(rect.height * 0.3, 2) : h * jointRatio) * jointScale
    let top = (small ? h * 0.45 : h * topRatio) * cuts
    let slot = (small ? h * 0.24 : h * slotRatio) * cuts
    let cx = rect.midX, a = cx - n / 2, b = cx + n / 2
    let minY = rect.minY, maxY = rect.maxY

    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX, y: maxY))
    path.addLine(to: CGPoint(x: a, y: maxY))
    path.addLine(to: CGPoint(x: cx, y: maxY - top))
    path.addLine(to: CGPoint(x: b, y: maxY))
    path.addLine(to: CGPoint(x: rect.maxX, y: maxY))
    path.addLine(to: CGPoint(x: rect.maxX, y: minY))
    path.addLine(to: CGPoint(x: b, y: minY))
    if small {
      path.addLine(to: CGPoint(x: b, y: minY + slot))
      path.addLine(to: CGPoint(x: a, y: minY + slot))
    } else {
      path.addLine(to: CGPoint(x: b, y: minY + slot))
      path.addLine(to: CGPoint(x: cx, y: minY))
      path.addLine(to: CGPoint(x: a, y: minY + slot))
    }
    path.addLine(to: CGPoint(x: a, y: minY))
    path.addLine(to: CGPoint(x: rect.minX, y: minY))
    path.closeSubpath()
    return path
  }
}
