import Foundation

private let excerptRadius = 260

private func onOneLine(_ text: String) -> String {
  withPlainLetters(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
}

func excerpt(of body: String, around citedAs: String) -> String {
  let flattened = onOneLine(body)
  guard let found = flattened.range(of: citedAs.split(whereSeparator: \.isWhitespace).joined(separator: " "))
  else { return String(flattened.prefix(excerptRadius * 2)) }
  let start = flattened.index(found.lowerBound, offsetBy: -excerptRadius, limitedBy: flattened.startIndex)
    ?? flattened.startIndex
  let end = flattened.index(found.upperBound, offsetBy: excerptRadius, limitedBy: flattened.endIndex)
    ?? flattened.endIndex
  return (start == flattened.startIndex ? "" : "… ") + flattened[start..<end]
    + (end == flattened.endIndex ? "" : " …")
}

/// FTS snippets ignore matches found only in the folded columns.
func excerptShowingTerms(snippet: String, body: String, terms: [String]) -> String {
  let snippet = withPlainLetters(snippet)
  guard !terms.isEmpty, !terms.contains(where: { rangeOfWordForm($0, in: snippet) != nil }) else { return snippet }
  let flattened = onOneLine(body)
  guard let found = terms.lazy.compactMap({ rangeOfWordForm($0, in: flattened) }).first else { return snippet }
  return excerpt(of: flattened, around: String(flattened[found]))
}

/// Finds a term, or for an English word another form of it, such as "condition" for "conditions".
func rangeOfWordForm(_ term: String, in text: String) -> Range<String.Index>? {
  let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  guard term.unicodeScalars.allSatisfy({ $0.isASCII }) else {
    return text.range(of: term, options: options) ?? rangeOfWrappedWord(term, from: "", in: text)
  }
  let sharedStart = term.count > 4 ? String(term.prefix(max(4, (term.count + 1) / 2))) : term
  for wordStart in [term, sharedStart] {
    if let found = text.range(of: "\\b" + NSRegularExpression.escapedPattern(for: wordStart),
      options: options.union(.regularExpression)) { return found }
  }
  return rangeOfWrappedWord(term, from: "\\b", in: text)
}

/// Finds a word that continues on the next line, with a hyphen or, in Chinese and Japanese, without one.
private func rangeOfWrappedWord(_ term: String, from start: String, in text: String) -> Range<String.Index>? {
  var pattern = start
  for (index, character) in zip(term.indices, term) {
    if index != term.startIndex {
      let isUnspaced = character.unicodeScalars.first.map(isUnspacedScript) ?? false
      pattern += isUnspaced ? "\\s?" : "(?:[-\u{2010}\u{00AD}]\\s+)?"
    }
    pattern += NSRegularExpression.escapedPattern(for: String(character))
  }
  return text.range(of: pattern, options: [.regularExpression, .caseInsensitive])
}

func excerpt(of body: String, aroundAnyOf terms: [String]) -> String {
  let flattened = onOneLine(body)
  guard let found = terms.lazy.compactMap({ rangeOfWordForm($0, in: flattened) }).first
  else { return String(flattened.prefix(excerptRadius * 2)) }
  return excerpt(of: flattened, around: String(flattened[found]))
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

/// Cuts a passage to size around the first searched word it shows.
func shortened(_ passage: String, toBytes limit: Int, around terms: [String]) -> String {
  guard passage.utf8.count > limit else { return passage }
  let found = terms.lazy.compactMap { rangeOfWordForm($0, in: passage) }.first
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
