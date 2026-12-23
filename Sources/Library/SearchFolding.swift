import Foundation

/// Han and kana, written without spaces between words.
func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.value {
  case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
  default: false
  }
}

private func isLatin(_ scalar: Unicode.Scalar) -> Bool {
  scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)
}

private func withoutCombiningMarks(_ character: Character) -> String {
  String(
    String.UnicodeScalarView(
      String(character).decomposedStringWithCanonicalMapping.unicodeScalars.filter {
        $0.properties.generalCategory != .nonspacingMark
      }))
}

/// The tokenizer already removes Latin diacritics; other scripts and unspaced text need help.
func needsFolding(_ text: String) -> Bool {
  text.unicodeScalars.contains { scalar in
    isUnspacedScript(scalar)
      || (!isLatin(scalar) && scalar.properties.generalCategory == .nonspacingMark)
      || (!isLatin(scalar) && scalar.properties.canonicalCombiningClass == .notReordered
        && String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars.count > 1)
  }
}

/// Removes combining marks and indexes unspaced text one character at a time.
/// Single characters cost about half the index space of overlapping pairs; phrases keep words exact.
func foldedForSearch(_ text: String) -> String {
  var output = ""
  for character in text {
    if let scalar = character.unicodeScalars.first, isUnspacedScript(scalar) {
      output += " \(character) "
    } else {
      output += withoutCombiningMarks(character)
    }
  }
  return output
}

func foldedIfNeeded(_ text: String) -> String {
  needsFolding(text) ? foldedForSearch(text) : ""
}

private let softHyphen: Character = "\u{00AD}"
private let lineEndHyphens: Set<Character> = ["-", "\u{2010}", softHyphen]

/// Writes joined letters such as "ﬃ" one by one and drops soft hyphens; the tokenizer does neither.
func withPlainLetters(_ text: String) -> String {
  func isJoinedLetter(_ scalar: Unicode.Scalar) -> Bool { (0xFB00...0xFB06).contains(scalar.value) }
  guard text.unicodeScalars.contains(where: { $0.value == 0xAD || isJoinedLetter($0) }) else { return text }
  var plain = String.UnicodeScalarView()
  for scalar in text.unicodeScalars where scalar.value != 0xAD {
    if isJoinedLetter(scalar) {
      plain.append(contentsOf: String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars)
    } else {
      plain.append(scalar)
    }
  }
  return String(plain)
}

/// Neighbouring words kept with a rejoined word, so a short quoted phrase around it matches too.
private let neighboursOfRejoinedWord = 4
/// A private-use character is a word to the tokenizer, so no phrase matches across it.
private let phraseBreak = " \u{E000} "

/// Words that a line end or a joined letter hides from the index, written whole with their neighbours.
/// The page's own text stays as it is, because "well-" and "being" may also be a hyphenated word.
func rejoinedWords(in text: String) -> String {
  var words = [String]()
  var rejoined = [Int]()
  for line in text.split(whereSeparator: \.isNewline) {
    for (position, word) in line.split(whereSeparator: \.isWhitespace).enumerated() {
      if position == 0, let lineEnd = words.last, let hyphen = lineEnd.last, lineEndHyphens.contains(hyphen),
        lineEnd.dropLast().last?.isLetter == true, word.first?.isLowercase == true
      {
        words[words.count - 1] = String(lineEnd.dropLast()) + word
        if rejoined.last != words.count - 1 { rejoined.append(words.count - 1) }
      } else {
        words.append(String(word))
      }
    }
  }
  let hasOnlyPlainLetters = withPlainLetters(text) == text
  if !hasOnlyPlainLetters {
    let plainWords = words.map(withPlainLetters)
    rejoined = words.indices.filter { rejoined.contains($0) || plainWords[$0] != words[$0] }
    words = plainWords
  }
  var passages = [Range<Int>]()
  for index in rejoined {
    let start = max(0, index - neighboursOfRejoinedWord)
    let end = min(words.count, index + neighboursOfRejoinedWord + 1)
    if let last = passages.last, start <= last.upperBound {
      passages[passages.count - 1] = last.lowerBound..<end
    } else {
      passages.append(start..<end)
    }
  }
  return passages.map { words[$0].joined(separator: " ") }.joined(separator: phraseBreak)
}

enum SearchedPart {
  case textAndTitle, text, title

  fileprivate var columns: (asWritten: String, folded: String) {
    switch self {
    case .textAndTitle: ("body rejoined title_keywords", "folded_body folded_title")
    case .text: ("body rejoined", "folded_body")
    case .title: ("title_keywords", "folded_title")
    }
  }
}

/// Words between the first and the last searched one when they stand close together: a sentence or two.
private let closeWordDistance = 15

/// An FTS5 query matching pages where all the words or phrases stand close together.
func closeTogether(_ parts: [[String]]) -> String {
  func near(_ column: String, _ phrases: [String]) -> String {
    "({\(column)}: NEAR(\(phrases.map { "\"" + $0 + "\"" }.joined(separator: " ")), \(closeWordDistance)))"
  }
  let folded = parts.map { foldedForSearch($0.joined(separator: " ")).split(separator: " ").joined(separator: " ") }
  return near("body", parts.map { $0.joined(separator: " ") }) + " OR " + near("folded_body", folded)
}

/// The same for other forms of English words.
func wordFormsCloseTogether(_ words: [String]) -> String {
  "({body}: NEAR(\(words.map { "\"" + $0 + "\"" }.joined(separator: " ")), \(closeWordDistance)))"
}

/// An FTS5 query term matching the words as written or in folded form.
func searchTerm(for words: [String], in part: SearchedPart = .textAndTitle) -> String {
  let quoted = "\"" + words.joined(separator: " ") + "\""
  let folded = foldedForSearch(words.joined(separator: " "))
    .split(separator: " ").joined(separator: " ")
  let foldedQuoted = "\"" + folded + "\""
  return "({\(part.columns.asWritten)}: \(quoted) OR {\(part.columns.folded)}: \(foldedQuoted))"
}
