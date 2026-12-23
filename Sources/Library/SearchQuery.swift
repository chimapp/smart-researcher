import Foundation

struct SearchFilters {
  var folder = ""
  var author = ""
  var reference = ""
  /// Limits the search to one book.
  var sourceID = ""
}

let maxWordings = 5
private let maxTermsPerWording = 20

/// One way of putting the question. A search merges the matches of several.
struct Wording {
  let references: [SubjectReference]
  let phrases: [[String]]
  let keywords: [String]
  /// Common words the search leaves out, kept so that results can still show them.
  var skippedWords: [String] = []
  var terms: [String] { keywords + phrases.joined() }
}

struct SearchRequest {
  let wordings: [Wording]
  var filters: SearchFilters
  var referenceLabels: [String] {
    var seen = Set<String>()
    return wordings.flatMap(\.references).map(\.label).filter { seen.insert($0).inserted }
  }
}

private let phrasePattern = try! NSRegularExpression(pattern: #"["“”„]([^"“”„]+)["“”„]"#)

private let apostrophes: Set<Character> = ["'", "\u{2019}", "\u{02BC}"]

/// English words that say nothing about a page's subject. The list stays short, because in some titles and
/// languages a longer one would leave out words that matter.
private let commonWords: Set<String> = [
  "a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with",
]

func isCommonWord(_ word: String) -> Bool { commonWords.contains(word.lowercased()) }

/// Leaves out the single letters an apostrophe cuts off, such as in "Weber's" and "l'éducation":
/// a page about Weber need not say "Weber's".
private func keywords(in text: String) -> [String] {
  text.split { !$0.isLetter && !$0.isNumber && !apostrophes.contains($0) }.flatMap { word -> [String] in
    let parts = word.split(whereSeparator: apostrophes.contains).map(String.init)
    let longParts = parts.filter { $0.count > 1 }
    return parts.count > 1 && !longParts.isEmpty ? longParts : parts
  }
}

/// Quoted text becomes exact phrases; the rest becomes keywords.
private func phrasesAndKeywords(_ text: String) -> (phrases: [[String]], keywords: [String]) {
  var remainder = text
  var phrases = [[String]]()
  for match in phrasePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
    guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text)
    else { continue }
    let words = text[inner].split { !$0.isLetter && !$0.isNumber }.map(String.init)
    if !words.isEmpty { phrases.insert(words, at: 0) }
    remainder.replaceSubrange(whole, with: " ")
  }
  return (phrases, keywords(in: remainder))
}

struct SQLParameters {
  private(set) var values: [String] = []

  mutating func placeholder(_ value: String) -> String {
    values.append(value)
    return "?\(values.count)"
  }
}

/// A reference filter must be one whole reference; a pack that is off gets its own message.
private func requestedReferences(_ filter: String, packs: [SubjectPack]) throws -> [SubjectReference] {
  func wholeReferences(from candidates: [SubjectPack]) -> [SubjectReference]? {
    let requested = subjectReferences(inQuery: filter, packs: candidates)
    let leftover = requested.remainder.contains { $0.isLetter || $0.isNumber }
    return requested.references.isEmpty || leftover ? nil : requested.references
  }
  if let references = wholeReferences(from: packs) { return references }
  if let switchedOff = optionalSubjectPacks.first(where: { pack in
    !packs.contains { $0.id == pack.id } && wholeReferences(from: [pack]) != nil
  }) {
    throw LibraryError(
      .subjectSearchOff,
      "\(switchedOff.name) search is off. The researcher can turn it on in Smart Researcher: Library › Advanced options.")
  }
  let forms = packs.map { "\($0.name): \($0.examplesForChatGPT)" }.joined(separator: "; ")
  throw LibraryError(.unknownReference, "Unrecognized reference. Searchable forms are \(forms).")
}

/// Drops wordings that differ only in case, spacing or Latin accents, which a search ignores anyway.
private func distinctWordings(_ queries: [String]) -> [String] {
  var seen = Set<String>()
  return queries.filter { query in
    let spaced = query.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    return seen.insert(needsFolding(spaced) ? spaced : foldedForSearch(spaced)).inserted
  }
}

extension Store {
  func searchRequest(_ queries: [String], filters: SearchFilters = SearchFilters()) throws -> SearchRequest {
    let queries = distinctWordings(queries)
    guard !queries.isEmpty else { throw LibraryError(.invalidSearch) }
    guard queries.count <= maxWordings else {
      throw LibraryError(.invalidToolRequest, "Use at most \(maxWordings - 1) other_wordings.")
    }
    let packs = try enabledSubjectPacks()
    let filterReferences =
      filters.reference.isEmpty ? [] : try requestedReferences(filters.reference, packs: packs)
    let wordings = try queries.map { query in
      let (references, remainder) = subjectReferences(inQuery: query, packs: packs)
      let (phrases, keywords) = phrasesAndKeywords(remainder)
      let meaningful = keywords.filter { !isCommonWord($0) }
      // Common words are searched only when nothing else is left.
      let hasOtherTerms = !(meaningful.isEmpty && phrases.isEmpty && references.isEmpty)
      let wording = Wording(
        references: references + filterReferences, phrases: phrases, keywords: hasOtherTerms ? meaningful : keywords,
        skippedWords: hasOtherTerms ? keywords.filter(isCommonWord) : [])
      guard wording.terms.count <= maxTermsPerWording, !(wording.terms.isEmpty && wording.references.isEmpty)
      else { throw LibraryError(.invalidSearch) }
      return wording
    }
    var normalized = filters
    normalized.author = foldedForMatching(filters.author.trimmingCharacters(in: .whitespaces))
    normalized.folder = foldedForMatching(filters.folder)
    if !filters.sourceID.isEmpty { normalized.sourceID = try validatedSourceID(filters.sourceID) }
    return SearchRequest(wordings: wordings, filters: normalized)
  }
}
