//
//  PDFCompressionAdvisor.swift
//  Matter
//
//  Six presets is too many to compare by eye, and on most PDFs several of
//  them land on nearly the same size. The advisor turns the six results into
//  at most three cards, one per intent, and drops any card that would cost
//  quality without buying a real size reduction:
//
//  - Print: the best-looking option that still saves something. Lossless
//    (identical pixels) when it saves at least 10%, otherwise 200 dpi.
//  - Screen & email: 150 dpi, the recommended default.
//  - Smallest: the smallest colour option (or greyscale, if asked for).
//
//  A card is shown only if it is at least 15% smaller than the card before it
//  (higher quality); otherwise the higher-quality card already does the job.
//  Options that don't shrink the file at all are never suggested. With a
//  target size, the highest-quality option that fits is marked — and added
//  as its own card if none of the three intents is that option.
//

import Foundation

nonisolated enum PDFCompressionAdvisor {
  enum Intent: String, Codable, Sendable { case print, screen, smallest, target }

  struct Card: Equatable, Sendable {
    let intent: Intent
    let presetID: String
    let size: Int64
    var fitsTarget = false
  }

  struct Outcome: Equatable, Sendable {
    var cards: [Card]
    /// Set when every option lands within a few percent of the original.
    var nothingToGain: Bool
    /// Target given but no option reaches it.
    var targetUnreachable: Bool
  }

  static let minimumSaving = 0.03
  static let losslessWorthIt = 0.10
  static let meaningfulStep = 0.15

  /// `sizes` maps preset id to output size for the finished presets.
  static func advise(
    sizes: [String: Int64],
    originalSize: Int64,
    grayscale: Bool,
    targetBytes: Int64?
  ) -> Outcome {
    func saves(_ id: String, atLeast fraction: Double) -> Bool {
      guard let size = sizes[id], originalSize > 0 else { return false }
      return Double(size) <= Double(originalSize) * (1 - fraction)
    }
    func useful(_ id: String) -> Bool { saves(id, atLeast: minimumSaving) }

    var candidates: [(Intent, String)] = []
    if saves("lossless", atLeast: losslessWorthIt) {
      candidates.append((.print, "lossless"))
    } else if useful("high") {
      candidates.append((.print, "high"))
    }
    if useful("balanced") { candidates.append((.screen, "balanced")) }
    let smallestIDs = grayscale ? ["extremeGray"] : ["strong", "extreme"]
    if let smallest = smallestIDs.filter(useful).min(by: { sizes[$0]! < sizes[$1]! }) {
      candidates.append((.smallest, smallest))
    }

    var cards: [Card] = []
    for (intent, id) in candidates {
      let size = sizes[id]!
      if let previous = cards.last, Double(size) > Double(previous.size) * (1 - meaningfulStep) {
        continue
      }
      cards.append(Card(intent: intent, presetID: id, size: size))
    }

    var targetUnreachable = false
    if let targetBytes {
      // Presets are ordered best quality first, so the first fit is the best one.
      let fit = PDFCompressionPreset.all
        .filter { !$0.grayscale || grayscale }
        .first { preset in sizes[preset.id].map { $0 <= targetBytes } ?? false }
      if let fit {
        if let index = cards.firstIndex(where: { $0.presetID == fit.id }) {
          cards[index].fitsTarget = true
        } else {
          var card = Card(intent: .target, presetID: fit.id, size: sizes[fit.id]!)
          card.fitsTarget = true
          cards.append(card)
          cards.sort { lhs, rhs in lhs.size > rhs.size }
        }
      } else if !sizes.isEmpty {
        targetUnreachable = true
      }
    }

    return Outcome(cards: cards, nothingToGain: candidates.isEmpty && !sizes.isEmpty, targetUnreachable: targetUnreachable)
  }
}
