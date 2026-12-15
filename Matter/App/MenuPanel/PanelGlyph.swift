//
//  PanelGlyph.swift
//  Matter
//
//  The menu panel's icons in the dot language: a 5×5 grid with the corners
//  off, like the Matter widget's dot matrix. "#" is a bright dot, "+" a soft
//  one. Pointed at, an icon brightens a little; nothing moves.
//

import SwiftUI

enum PanelGlyph {
  case area, markup, full, text, more, window, scroll, subject, smart, app, delayed
  case recordApp, meeting, camera, sound, film, producer, motion, browser
  case history, clip, compress, download, settings, quit

  var rows: [String] {
    switch self {
    case .area: [".#.#.", "#...#", ".....", "#...#", ".#.#."]
    case .markup: ["...#.", "..#+#", ".#+#.", "##+..", "#...."]
    case .full: [".###.", "#...#", "#...#", "#...#", ".###."]
    case .text: [".###.", "..#..", "..#..", "..#..", ".###."]
    case .more: [".....", ".....", "#.#.#", ".....", "....."]
    case .window: [".###.", "#####", "#...#", "#...#", ".###."]
    case .scroll: ["..#..", ".###.", ".....", ".###.", "..#.."]
    case .subject: ["..#..", ".###.", "#####", ".###.", "..#.."]
    case .smart: [".#+#.", "#...#", "+.#.+", "#...#", ".#+#."]
    case .app: [".###.", "#+++#", "#+++#", "#+++#", ".###."]
    case .delayed: [".###.", "#.#.#", "#.##+", "#...#", ".###."]
    case .recordApp: [".###.", "#+++#", "#+#+#", "#+++#", ".###."]
    case .meeting: [".###.", "#...#", "#+++#", ".###.", ".#..."]
    case .camera: [".....", "###.#", "#####", "###.#", "....."]
    case .sound: ["..#..", ".##.#", "###+#", ".##.#", "..#.."]
    case .film: [".#.#.", "#####", "#+++#", "#####", ".#.#."]
    case .producer: [".#...", ".##..", ".###.", ".##..", ".#..."]
    case .motion: ["..#..", "..+..", "#+#+#", "..+..", "..#.."]
    case .browser: [".###.", "#.#.#", "#####", "#.#.#", ".###."]
    case .history: [".###.", "#.#.#", "#.##+", "#...#", ".###."]
    case .clip: ["..#..", ".###.", "#+++#", "#+++#", ".###."]
    case .compress: ["#...#", ".#.#.", "..#..", ".#.#.", "#...#"]
    case .download: ["..#..", "..#..", "#.#.#", ".###.", "..#.."]
    case .settings: ["..#..", ".###.", "##.##", ".###.", "..#.."]
    case .quit: ["..#..", "#.#.#", "#...#", "#...#", ".###."]
    }
  }

  /// The icon for a panel item.
  static func of(_ item: MenuPanelItem) -> PanelGlyph {
    switch item.action {
    case .captureArea: .area
    case .captureAreaAnnotate: .markup
    case .captureFullscreen: .full
    case .captureOCR: .text
    case .toggleMoreCaptures: .more
    case .captureActiveWindow: .window
    case .scrollingCapture: .scroll
    case .captureObjectCutout: .subject
    case .captureSmartElement: .smart
    case .captureApplication: .app
    case .captureDelayed: .delayed
    case .recordApplication: .recordApp
    case .recordMeeting: .meeting
    case .cameraStudio: .camera
    case .soundStudio: .sound
    case .videoEditor: .film
    case .videoProducer: .producer
    case .videoLibrary: .motion
    case .browserStudio: .browser
    case .history: .history
    case .clipboard: .clip
    case .compress: .compress
    #if MATTER_PERSONAL || DEBUG
    case .downloadVideo: .download
    #endif
    case .settings, .grantPermission: .settings
    case .quit: .quit
    case .whatsNew: .smart
    case .openBase, .recordScreen, .pauseResumeRecording, .stopRecording: .full
    }
  }
}

/// A glyph drawn in dots; `lit` brightens it gently (pointed at).
struct PanelGlyphView: View {
  let glyph: PanelGlyph
  var size: CGFloat = 20
  var lit = false
  var color: Color = MenuPanelStyle.chalk

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let rows = glyph.rows
    Canvas { context, canvasSize in
      let pitch = canvasSize.width / 5
      let radius = pitch * 0.34
      for (r, row) in rows.enumerated() {
        for (c, cell) in row.enumerated() where !DotMatrixEngine.isMasked(r, c) {
          let opacity: Double = switch cell {
          case "#": 1
          case "+": 0.45
          default: 0.08
          }
          let rect = CGRect(
            x: (CGFloat(c) + 0.5) * pitch - radius, y: (CGFloat(r) + 0.5) * pitch - radius,
            width: radius * 2, height: radius * 2
          )
          context.fill(Path(ellipseIn: rect), with: .color(color.opacity(opacity)))
        }
      }
    }
    .frame(width: size, height: size)
    .opacity(lit ? 1 : 0.82)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: lit)
    .accessibilityHidden(true)
  }
}
