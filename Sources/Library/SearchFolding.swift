import Foundation

/// Han and kana, written without spaces between words.
private func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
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

enum SearchedPart {
  case textAndTitle, text, title

  fileprivate var columns: (asWritten: String, folded: String) {
    switch self {
    case .textAndTitle: ("body title_keywords", "folded_body folded_title")
    case .text: ("body", "folded_body")
    case .title: ("title_keywords", "folded_title")
    }
  }
}

/// An FTS5 query term matching the words as written or in folded form.
func searchTerm(for words: [String], in part: SearchedPart = .textAndTitle) -> String {
  let quoted = "\"" + words.joined(separator: " ") + "\""
  let folded = foldedForSearch(words.joined(separator: " "))
    .split(separator: " ").joined(separator: " ")
  let foldedQuoted = "\"" + folded + "\""
  return "({\(part.columns.asWritten)}: \(quoted) OR {\(part.columns.folded)}: \(foldedQuoted))"
}
