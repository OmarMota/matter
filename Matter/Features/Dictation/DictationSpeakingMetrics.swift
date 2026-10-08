//
//  DictationSpeakingMetrics.swift
//  Matter
//
//  How someone actually speaks, counted on what Whisper heard — the raw
//  dictations and your own turns in meetings — never on the polished text,
//  which drops the fillers and the swearing. Italian and English word lists.
//

import Foundation

struct SpeakingMetrics: Codable, Equatable {
  struct Count: Codable, Equatable {
    var word: String
    var count: Int
  }

  var words: Int
  var fillers: Int
  var topFillers: [Count]
  var swears: Int
  var topSwears: [Count]
  /// Average words per sentence, and the share of sentences over 30 words.
  var sentenceWords: Double
  var longSentences: Double
  /// The same word twice in a row ("che che", "the the").
  var repeats: Int
  /// Distinct words per 100, over the most recent 1,000 words.
  var variety: Double

  var fillersPer100: Double { words > 0 ? Double(fillers) / Double(words) * 100 : 0 }

  static func measure(_ texts: [String]) -> SpeakingMetrics {
    var words = 0, repeats = 0
    var fillers: [String: Int] = [:], swears: [String: Int] = [:]
    var sentences: [Int] = []
    var recent: [String] = []

    for text in texts {
      let lower = text.lowercased()
      for phrase in fillerPhrases {
        let n = lower.components(separatedBy: phrase).count - 1
        if n > 0 { fillers[phrase, default: 0] += n }
      }
      for sentence in lower.split(whereSeparator: { ".?!\n".contains($0) }) {
        let tokens = tokenize(String(sentence))
        guard !tokens.isEmpty else { continue }
        sentences.append(tokens.count)
        words += tokens.count
        var previous: String?
        for token in tokens {
          if fillerWords.contains(token) { fillers[token, default: 0] += 1 }
          if let swear = swear(token) { swears[swear, default: 0] += 1 }
          if token == previous, token.count > 1 { repeats += 1 }
          previous = token
          recent.append(token)
        }
      }
    }

    let tail = recent.suffix(1_000)
    func top(_ counts: [String: Int]) -> [Count] {
      counts.sorted { $0.value > $1.value }.prefix(3).map { Count(word: $0.key, count: $0.value) }
    }
    return SpeakingMetrics(
      words: words,
      fillers: fillers.values.reduce(0, +),
      topFillers: top(fillers),
      swears: swears.values.reduce(0, +),
      topSwears: top(swears),
      sentenceWords: sentences.isEmpty ? 0 : Double(words) / Double(sentences.count),
      longSentences: sentences.isEmpty ? 0 : Double(sentences.filter { $0 > 30 }.count) / Double(sentences.count),
      repeats: repeats,
      variety: tail.isEmpty ? 0 : Double(Set(tail).count) / Double(tail.count) * 100
    )
  }

  private static func tokenize(_ text: String) -> [String] {
    text.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
  }

  /// One word each; counted as tokens.
  private static let fillerWords: Set<String> = [
    "ehm", "eh", "ehh", "uhm", "uh", "um", "umm", "mmm", "mh", "cioè", "tipo", "praticamente", "diciamo",
    "insomma", "vabbè", "vabbe", "boh", "sostanzialmente", "effettivamente", "basically", "literally", "actually",
  ]
  /// Several words; counted as substrings.
  private static let fillerPhrases = ["in pratica", "come dire", "non so", "you know", "i mean", "kind of", "sort of"]

  /// The swear word a token belongs to, by stem ("cazzate" → "cazzo").
  private static func swear(_ token: String) -> String? {
    for (stem, word) in swearStems where token.hasPrefix(stem) { return word }
    return swearWords.contains(token) ? token : nil
  }

  private static let swearStems: [(String, String)] = [
    ("cazz", "cazzo"), ("stronz", "stronzo"), ("vaffancul", "vaffanculo"), ("fancul", "vaffanculo"),
    ("minchi", "minchia"), ("coglion", "coglione"), ("puttan", "puttana"), ("incazz", "incazzato"),
    ("fuck", "fuck"), ("shit", "shit"), ("bullshit", "bullshit"), ("asshole", "asshole"), ("bastard", "bastardo"),
  ]
  private static let swearWords: Set<String> = ["merda", "merde", "troia", "porco", "porca", "damn", "crap", "bitch"]
}
