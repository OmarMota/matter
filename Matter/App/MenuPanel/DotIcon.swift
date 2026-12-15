//
//  DotIcon.swift
//  Matter
//
//  The menu panel's icons, drawn in dots on a 9 × 9 grid (brand/menu-panel.html
//  is the source of the shapes). Lit cells are dots in the text colour, the
//  rest faint; when the row is highlighted the dots light up again one after
//  another.
//

import SwiftUI

/// Names of the dot icons. The grids are the brand file's `ICONS`.
enum DotIconName: String, CaseIterable {
  case area, markup, full, text, more, rec, app, browser, camera, sound, film, producer, motion
  case history, clip, compress, voice, settings, quit, keys
  #if MATTER_PERSONAL || DEBUG
  case download
  #endif

  /// Nine rows of nine cells; "#" is a dot.
  var rows: [String] {
    switch self {
    case .area: return ["###...###", "#.......#", "#.......#", ".........", ".........", ".........", "#.......#", "#.......#", "###...###"]
    case .markup: return [".......##", "......###", ".....###.", "....###..", "...###...", "..###....", ".###.....", "##.......", "#........"]
    case .full: return ["#########", "#.......#", "#.......#", "#.......#", "#.......#", "#.......#", "#.......#", "#.......#", "#########"]
    case .text: return ["#########", "#########", "....#....", "....#....", "....#....", "....#....", "....#....", "....#....", "...###..."]
    case .more: return [".........", ".........", ".........", ".........", "##.##.##.", ".........", ".........", ".........", "........."]
    case .rec: return ["..#####..", ".#.....#.", "#.......#", "#..###..#", "#..###..#", "#..###..#", "#.......#", ".#.....#.", "..#####.."]
    case .app: return ["#########", "#########", "#.......#", "#.......#", "#..###..#", "#..###..#", "#.......#", "#.......#", "#########"]
    case .browser: return ["#########", "#.......#", "#..#....#", "#..##...#", "#..###..#", "#..##...#", "#########", "....#....", "..#####.."]
    case .camera: return [".........", "######...", "#....#..#", "#....#.##", "#....####", "#....#.##", "#....#..#", "######...", "........."]
    case .sound: return ["....#....", "....#....", "..#.#.#..", "..#.#.#..", "#.#.#.#.#", "..#.#.#..", "..#.#.#..", "....#....", "....#...."]
    case .film: return ["#########", "#.#.#.#.#", "#########", "#.......#", "#.......#", "#.......#", "#########", "#.#.#.#.#", "#########"]
    case .producer: return ["#..#..#..", "#########", "#.......#", "#..#....#", "#..##...#", "#..###..#", "#..##...#", "#..#....#", "#########"]
    case .motion: return ["####.####", "#..#.#..#", "#..#.#..#", "####.####", ".........", "####.####", "#..#.#..#", "#..#.#..#", "####.####"]
    case .history: return ["..#####..", ".#.....#.", "#...#...#", "#...#...#", "#...###.#", "#.......#", "#.......#", ".#.....#.", "..#####.."]
    case .clip: return ["..#####..", "#########", "#.......#", "#.#####.#", "#.......#", "#.####..#", "#.......#", "#.......#", "#########"]
    case .compress: return ["#.......#", ".#.....#.", "..#...#..", ".........", "....#....", ".........", "..#...#..", ".#.....#.", "#.......#"]
    case .voice: return ["...###...", "..#####..", "..#####..", "..#####..", "..#####..", "#.#####.#", ".#.....#.", "..#####..", "....#...."]
    case .settings: return ["...#.#...", ".#.###.#.", "..#...#..", "###...###", "..#...#..", "###...###", "..#...#..", ".#.###.#.", "...#.#..."]
    case .quit: return ["....#....", "..#.#.#..", ".#..#..#.", "#...#...#", "#.......#", "#.......#", ".#.....#.", "..#####..", "........."]
    case .keys: return [".........", "#########", "#.#.#.#.#", "#########", "#.#.#.#.#", "#########", "#..###..#", "#########", "........."]
    #if MATTER_PERSONAL || DEBUG
    case .download: return ["....#....", "....#....", "....#....", "..#.#.#..", "...###...", "....#....", ".........", "#.......#", "#########"]
    #endif
    }
  }

  /// Lit cells in reading order (the order they light up in).
  var litCells: [(x: Int, y: Int)] {
    var cells: [(x: Int, y: Int)] = []
    for (y, row) in rows.enumerated() {
      for (x, char) in row.enumerated() where char == "#" {
        cells.append((x, y))
      }
    }
    return cells
  }
}

/// A dot icon in the current foreground style. `lit` replays the light-up:
/// every lit dot fades from 20% to full, 6 ms after the one before it.
struct DotIcon: View {
  let name: DotIconName
  var size: CGFloat = 18
  var lit = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var litAt: Date?

  private static let fade: Double = 0.36
  private static let stagger: Double = 0.006

  var body: some View {
    Group {
      if let litAt, !reduceMotion {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: false)) { timeline in
          dots(elapsed: timeline.date.timeIntervalSince(litAt))
        }
      } else {
        dots(elapsed: nil)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .onChange(of: lit) { _, isLit in
      litAt = isLit ? Date() : nil
      guard isLit else { return }
      // Stop the timeline once the last dot has finished fading in.
      let duration = Self.fade + Self.stagger * Double(name.litCells.count)
      let started = litAt
      DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) {
        if litAt == started { litAt = nil }
      }
    }
  }

  /// `elapsed` since the light-up began, nil when resting (all lit dots full).
  private func dots(elapsed: Double?) -> some View {
    Canvas { context, canvasSize in
      let cell = canvasSize.width / 9
      let radius = cell * 0.36
      let rows = name.rows
      var index = 0
      for (y, row) in rows.enumerated() {
        for (x, char) in row.enumerated() {
          let center = CGPoint(x: (CGFloat(x) + 0.5) * cell, y: (CGFloat(y) + 0.5) * cell)
          if char == "#" {
            var opacity = 1.0
            if let elapsed {
              let t = min(1, max(0, (elapsed - Double(index) * Self.stagger) / Self.fade))
              let eased = 1 - (1 - t) * (1 - t)
              opacity = 0.2 + 0.8 * eased
            }
            index += 1
            var dot = context
            dot.opacity = opacity
            dot.fill(Path(ellipseIn: circle(center, radius)), with: .foreground)
          } else {
            var dot = context
            dot.opacity = 0.14
            dot.fill(Path(ellipseIn: circle(center, radius * 0.7)), with: .foreground)
          }
        }
      }
    }
  }

  private func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
  }
}
