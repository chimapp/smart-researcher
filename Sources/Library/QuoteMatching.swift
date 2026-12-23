import Foundation

enum QuoteDifference: String, CaseIterable {
  case typography = "quotation marks, dashes, ligatures or spacing"
  case lineBreakHyphenation = "hyphens or line-break hyphenation"
  case letterCase = "letter case"
  case diacritics = "diacritics or vowel points"
}

/// Each normalized character remembers its offset in the original page text.
struct NormalizedText {
  var characters: [Character] = []
  var originalOffsets: [Int] = []
}

private let singleQuotes: Set<Character> = ["‘", "’", "‚", "‛", "′", "`", "´"]
private let doubleQuotes: Set<Character> = ["“", "”", "„", "‟", "″", "«", "»"]
private let dashes: Set<Character> = ["‐", "‑", "‒", "–", "—", "―", "−"]
private let hyphens: Set<Character> = ["-", "‐", "‑", "\u{00AD}"]

private func typographic(_ character: Character) -> String {
  if character == "\u{00AD}" { return "" }
  if singleQuotes.contains(character) { return "'" }
  if doubleQuotes.contains(character) { return "\"" }
  if dashes.contains(character) { return "-" }
  return String(character).precomposedStringWithCompatibilityMapping
}

private func withoutMarks(_ text: String) -> String {
  String(
    String.UnicodeScalarView(
      text.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
        $0.properties.generalCategory != .nonspacingMark
      }))
}

/// Chinese and Japanese are written without spaces, so a space beside them is only a line end or layout.
private func isWrittenWithoutSpaces(_ character: Character) -> Bool {
  guard let scalar = character.unicodeScalars.first else { return false }
  return isUnspacedScript(scalar) || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
}

/// A hyphen between letters, optionally followed by a line break, joins the two words.
private func joinsWords(_ text: [Character], hyphenAt index: Int, after previous: Character?) -> Int? {
  guard hyphens.contains(text[index]), previous?.isLetter == true else { return nil }
  var next = index + 1
  var crossesLine = false
  while next < text.count, text[next].isWhitespace {
    if text[next].isNewline { crossesLine = true }
    next += 1
  }
  let gapIsLineBreakOrNone = next == index + 1 || crossesLine
  guard next < text.count, text[next].isLetter, gapIsLineBreakOrNone else { return nil }
  return next
}

func normalized(_ text: [Character], ignoring differences: Set<QuoteDifference>) -> NormalizedText {
  var result = NormalizedText()
  var index = 0
  while index < text.count {
    if differences.contains(.lineBreakHyphenation),
      let resume = joinsWords(text, hyphenAt: index, after: result.characters.last)
    {
      index = resume
      continue
    }
    let character = text[index]
    let ignoresTypography = differences.contains(.typography)
    if ignoresTypography && character.isWhitespace {
      let spaceStart = index
      while index < text.count, text[index].isWhitespace { index += 1 }
      let besides = [spaceStart > 0 ? text[spaceStart - 1] : nil, index < text.count ? text[index] : nil]
      if !result.characters.isEmpty, result.characters.last != " ", !besides.contains(where: { $0.map(isWrittenWithoutSpaces) ?? false }) {
        result.characters.append(" ")
        result.originalOffsets.append(spaceStart)
      }
      continue
    }
    var mapped = ignoresTypography ? typographic(character) : String(character)
    if differences.contains(.letterCase) { mapped = mapped.lowercased() }
    if differences.contains(.diacritics) { mapped = withoutMarks(mapped) }
    for output in mapped {
      result.characters.append(output)
      result.originalOffsets.append(index)
    }
    index += 1
  }
  if differences.contains(.typography), result.characters.last == " " {
    result.characters.removeLast()
    result.originalOffsets.removeLast()
  }
  return result
}

func occurrences(of needle: [Character], in haystack: [Character]) -> [Int] {
  guard !needle.isEmpty, needle.count <= haystack.count else { return [] }
  var starts = [Int]()
  for start in 0...(haystack.count - needle.count)
  where haystack[start] == needle[0] && Array(haystack[start..<start + needle.count]) == needle {
    starts.append(start)
  }
  return starts
}

/// The part of a text that no ignored difference can change, so a page without the quote's part cannot match.
func lettersAndNumbers(_ text: String) -> String {
  var kept = String.UnicodeScalarView()
  func keep(_ scalar: Unicode.Scalar) {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
      .decimalNumber, .letterNumber, .otherNumber:
      // Old forms of sigma lowercase to either of its two shapes.
      kept.append(scalar == "ς" ? "σ" : scalar)
    default: break
    }
  }
  for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
    switch scalar.value {
    case 0x61...0x7A, 0x30...0x39: kept.append(scalar)
    case 0x41...0x5A: kept.append(Unicode.Scalar(UInt8(scalar.value) + 0x20))
    case 0..<0x80: break
    default:
      if scalar.properties.changesWhenLowercased {
        scalar.properties.lowercaseMapping.decomposedStringWithCompatibilityMapping.unicodeScalars.forEach(keep)
      } else {
        keep(scalar)
      }
    }
  }
  return String(kept)
}

struct QuoteOccurrence {
  let page: Int
  let verbatim: String
  let before: String
  let after: String
  var continuesOnNextPage = false

  var json: JSONObject {
    var json: JSONObject = ["pdf_page": page, "pdf_text": verbatim, "text_before": before, "text_after": after]
    if continuesOnNextPage { json["continues_on_next_page"] = true }
    return json
  }
}

struct QuoteCheck {
  var differences: [QuoteDifference] = []
  var occurrences: [QuoteOccurrence] = []
  var pages: [Int] = []
}

private let contextCharacters = 160
private let maxReportedOccurrences = 3

private func occurrence(
  page: Int, original: [Character], start: Int, end: Int
) -> QuoteOccurrence {
  QuoteOccurrence(
    page: page, verbatim: String(original[start..<end]),
    before: String(original[max(0, start - contextCharacters)..<start]),
    after: String(original[end..<min(original.count, end + contextCharacters)]))
}

/// Tries an exact match first, then ignores one more kind of difference at a time, then looks across page breaks.
func checkQuote(_ quote: String, pages: [(number: Int, text: String)], runningHeads: Set<String> = []) -> QuoteCheck {
  var check = QuoteCheck()
  for (number, text) in pages {
    var searchStart = text.startIndex
    while let found = text.range(of: quote, options: .literal, range: searchStart..<text.endIndex) {
      if check.pages.last != number { check.pages.append(number) }
      if check.occurrences.count < maxReportedOccurrences {
        let original = Array(text)
        let start = text.distance(from: text.startIndex, to: found.lowerBound)
        let end = start + text[found].count
        check.occurrences.append(occurrence(page: number, original: original, start: start, end: end))
      }
      searchStart = found.upperBound
    }
  }
  if !check.pages.isEmpty { return check }
  check = checkIgnoringDifferences(quote, pages: pages)
  if !check.pages.isEmpty { return check }

  let reach = quote.count * 2 + contextCharacters
  let pageBreaks = zip(pages, pages.dropFirst()).compactMap { page, nextPage -> (number: Int, text: String)? in
    guard nextPage.number == page.number + 1,
      let text = textAcrossPageBreak(page.text, nextPage.text, heads: runningHeads, reach: reach)
    else { return nil }
    return (page.number, text)
  }
  check = checkIgnoringDifferences(quote, pages: pageBreaks)
  for index in check.occurrences.indices { check.occurrences[index].continuesOnNextPage = true }
  return check
}

private func checkIgnoringDifferences(_ quote: String, pages: [(number: Int, text: String)]) -> QuoteCheck {
  // Comparing character by character is slow, so it is kept for the few pages that can match.
  let quoteLetters = lettersAndNumbers(quote)
  let possiblePages = quoteLetters.isEmpty
    ? pages : pages.filter { lettersAndNumbers($0.text).range(of: quoteLetters, options: .literal) != nil }
  let quoteCharacters = Array(quote)
  let normalizedPages = { (ignored: Set<QuoteDifference>) in
    possiblePages.map { (number: $0.number, original: Array($0.text)) }.map {
      (number: $0.number, original: $0.original, text: normalized($0.original, ignoring: ignored))
    }
  }
  func matches(ignoring ignored: Set<QuoteDifference>) -> QuoteCheck {
    var found = QuoteCheck()
    let needle = normalized(quoteCharacters, ignoring: ignored).characters
    for page in normalizedPages(ignored) {
      for start in occurrences(of: needle, in: page.text.characters) {
        if found.pages.last != page.number { found.pages.append(page.number) }
        guard found.occurrences.count < maxReportedOccurrences else { continue }
        found.occurrences.append(
          occurrence(
            page: page.number, original: page.original,
            start: page.text.originalOffsets[start],
            end: page.text.originalOffsets[start + needle.count - 1] + 1))
      }
    }
    return found
  }
  var ignored = Set<QuoteDifference>()
  for difference in QuoteDifference.allCases {
    ignored.insert(difference)
    guard !matches(ignoring: ignored).pages.isEmpty else { continue }
    // Report only the differences this quote actually needs.
    for candidate in QuoteDifference.allCases where candidate != difference && ignored.contains(candidate) {
      ignored.remove(candidate)
      if matches(ignoring: ignored).pages.isEmpty { ignored.insert(candidate) }
    }
    var check = matches(ignoring: ignored)
    check.differences = QuoteDifference.allCases.filter(ignored.contains)
    return check
  }
  return QuoteCheck()
}
