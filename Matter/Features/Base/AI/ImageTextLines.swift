//
//  ImageTextLines.swift
//  Matter
//
//  The text in an image, line by line, with where each line sits. The detail
//  view lays these lines over the picture as invisible, selectable text, so
//  words can be selected and copied straight from the image. Apple Vision,
//  on device; run when an image is opened, nothing is stored.
//

import Foundation
import Vision

enum ImageTextLines {
  /// A line of text and its box, as fractions of the image with the origin
  /// at the top left (the way a web page measures).
  struct Line: Encodable, Equatable {
    var text: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
  }

  static func recognize(in url: URL) throws -> [Line] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true
    try VNImageRequestHandler(url: url).perform([request])
    return lines(from: (request.results ?? []).compactMap { observation in
      observation.topCandidates(1).first.map { ($0.string, observation.boundingBox) }
    })
  }

  /// Vision measures from the bottom left and returns lines in no useful
  /// order; these read top to bottom, then left to right.
  static func lines(from observations: [(text: String, box: CGRect)]) -> [Line] {
    observations
      .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.box.width > 0 && $0.box.height > 0 }
      .map { Line(text: $0.text, x: $0.box.minX, y: 1 - $0.box.maxY, width: $0.box.width, height: $0.box.height) }
      .sorted { a, b in
        // Same row when their middles are within half a line of each other.
        abs((a.y + a.height / 2) - (b.y + b.height / 2)) < min(a.height, b.height) / 2 ? a.x < b.x : a.y < b.y
      }
  }
}
