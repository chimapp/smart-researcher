import Foundation

private let excerptRadius = 400
let longestPassageCharacters = 2 * excerptRadius + 100
/// Searched words further apart than this are not shown in one excerpt.
private let widestSpanOfWords = 400
private let maxOccurrencesPerWord = 20

private func onOneLine(_ text: String) -> String {
  withPlainLetters(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
}

func excerpt(of body: String, around citedAs: String) -> String {
  let flattened = onOneLine(body)
  guard let found = flattened.range(of: citedAs.split(whereSeparator: \.isWhitespace).joined(separator: " "))
  else { return String(flattened.prefix(excerptRadius * 2)) }
  return excerpt(of: flattened, aroundRange: found)
}

private func excerpt(of flattened: String, aroundRange found: Range<String.Index>) -> String {
  let radius = max(excerptRadius - flattened.distance(from: found.lowerBound, to: found.upperBound) / 2, 0)
  let start = flattened.index(found.lowerBound, offsetBy: -radius, limitedBy: flattened.startIndex) ?? flattened.startIndex
  let end = flattened.index(found.upperBound, offsetBy: radius, limitedBy: flattened.endIndex) ?? flattened.endIndex
  return (start == flattened.startIndex ? "" : "… ") + flattened[start..<end] + (end == flattened.endIndex ? "" : " …")
}

/// The shortest stretch that shows the most of the searched words, or nil when none is found.
func closestWords(_ terms: [String], in text: String, within widest: Int = widestSpanOfWords) -> Range<String.Index>? {
  var occurrences = [(term: Int, range: Range<String.Index>, start: Int, end: Int)]()
  for (index, term) in Set(terms.map { $0.lowercased() }).sorted().enumerated() {
    var position = text.startIndex
    for _ in 0..<maxOccurrencesPerWord {
      guard let found = rangeOfWordForm(term, in: text, from: position), !found.isEmpty else { break }
      occurrences.append((index, found, found.lowerBound.utf16Offset(in: text), found.upperBound.utf16Offset(in: text)))
      position = found.upperBound
    }
  }
  occurrences.sort { $0.start < $1.start }
  var best: (terms: Int, length: Int, range: Range<String.Index>)?
  for (index, first) in occurrences.enumerated() {
    var shown = Set<Int>()
    for last in occurrences[index...] {
      let length = last.end - first.start
      guard length <= widest || last.start == first.start else { break }
      guard shown.insert(last.term).inserted, last.range.upperBound >= first.range.upperBound else { continue }
      if best == nil || shown.count > best!.terms || (shown.count == best!.terms && length < best!.length) {
        best = (shown.count, length, first.range.lowerBound..<last.range.upperBound)
      }
    }
  }
  return best?.range
}

/// Finds a term, or for an English word another form of it, such as "condition" for "conditions".
func rangeOfWordForm(_ term: String, in text: String, from position: String.Index? = nil) -> Range<String.Index>? {
  let searched = (position ?? text.startIndex)..<text.endIndex
  let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  guard term.unicodeScalars.allSatisfy({ $0.isASCII }) else {
    return text.range(of: term, options: options, range: searched) ?? rangeOfWrappedWord(term, from: "", in: text, searched)
  }
  let sharedStart = term.count > 4 ? String(term.prefix(max(4, (term.count + 1) / 2))) : term
  for wordStart in [term, sharedStart] {
    if let found = text.range(of: "\\b" + NSRegularExpression.escapedPattern(for: wordStart),
      options: options.union(.regularExpression), range: searched) { return found }
  }
  return rangeOfWrappedWord(term, from: "\\b", in: text, searched)
}

/// Finds a word that continues on the next line, with a hyphen or, in Chinese and Japanese, without one.
private func rangeOfWrappedWord(_ term: String, from start: String, in text: String, _ searched: Range<String.Index>)
  -> Range<String.Index>?
{
  var pattern = start
  for (index, character) in zip(term.indices, term) {
    if index != term.startIndex {
      let isUnspaced = character.unicodeScalars.first.map(isUnspacedScript) ?? false
      pattern += isUnspaced ? "\\s?" : "(?:[-\u{2010}\u{00AD}]\\s+)?"
    }
    pattern += NSRegularExpression.escapedPattern(for: String(character))
  }
  return text.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: searched)
}

func excerpt(of body: String, aroundAnyOf terms: [String]) -> String {
  let flattened = onOneLine(body)
  guard let found = closestWords(terms, in: flattened) else { return String(flattened.prefix(excerptRadius * 2)) }
  return excerpt(of: flattened, aroundRange: found)
}

/// Cuts text at a character boundary so its UTF-8 form fits. Bytes track ChatGPT tokens better than characters.
func shortened(_ text: String, toBytes limit: Int) -> String {
  guard text.utf8.count > limit else { return text }
  var kept = ""
  var bytes = "…".utf8.count
  for character in text {
    bytes += character.utf8.count
    guard bytes <= limit else { break }
    kept.append(character)
  }
  return kept + "…"
}

/// Cuts a passage to size around the place where most of the searched words stand together.
func shortened(_ passage: String, toBytes limit: Int, around terms: [String]) -> String {
  guard passage.utf8.count > limit else { return passage }
  // A byte limit allows fewer characters outside ASCII, and room is left for some words around those found.
  let found = closestWords(terms, in: passage, within: limit * passage.count / passage.utf8.count * 3 / 4)
    ?? passage.startIndex..<passage.startIndex
  var start = found.lowerBound
  var end = found.upperBound
  var remaining = limit - passage[found].utf8.count - 2 * "… ".utf8.count
  var canGrowBack = true
  var canGrowForward = true
  while canGrowBack || canGrowForward {
    if canGrowForward {
      canGrowForward = end < passage.endIndex && passage[end].utf8.count <= remaining
      if canGrowForward { remaining -= passage[end].utf8.count; end = passage.index(after: end) }
    }
    if canGrowBack {
      canGrowBack = start > passage.startIndex && passage[passage.index(before: start)].utf8.count <= remaining
      if canGrowBack { start = passage.index(before: start); remaining -= passage[start].utf8.count }
    }
  }
  // Whole words read better than cut ones; text without spaces is left as it is.
  if start > passage.startIndex, let space = passage[start..<found.lowerBound].prefix(20).firstIndex(of: " ") {
    start = passage.index(after: space)
  }
  if end < passage.endIndex, let space = passage[found.upperBound..<end].suffix(20).lastIndex(of: " ") { end = space }
  return (start == passage.startIndex ? "" : "… ") + passage[start..<end] + (end == passage.endIndex ? "" : " …")
}
