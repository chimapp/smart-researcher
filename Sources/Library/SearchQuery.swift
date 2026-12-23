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

  /// Equal for wordings that a search treats alike, whatever their word order, case, accents or skipped words.
  fileprivate var meaning: WordingMeaning {
    WordingMeaning(
      references: references.map {
        "\($0.pack) \($0.work) \($0.firstPosition) \($0.lastPosition)"
      }.sorted(),
      phrases: phrases.map { $0.map(foldedForComparison) }.sorted { $0.lexicographicallyPrecedes($1) },
      keywords: keywords.map(foldedForComparison).sorted())
  }
}

private struct WordingMeaning: Hashable {
  let references: [String]
  let phrases: [[String]]
  let keywords: [String]
}

struct SearchRequest {
  let wordings: [Wording]
  var filters: SearchFilters
  var referenceLabels: [String] {
    var seen = Set<String>()
    return wordings.flatMap(\.references).map(\.label).filter { seen.insert($0).inserted }
  }
}

let quotationMarks: Set<Character> = ["\"", "“", "”", "„"]
private let phrasePattern = try! NSRegularExpression(pattern: #"["“”„]([^"“”„]+)["“”„]"#)

private let apostrophes: Set<Character> = ["'", "\u{2019}", "\u{02BC}"]

/// English words that say nothing about a page's subject. The list stays short, because in some titles and
/// languages a longer one would leave out words that matter.
private let commonWords: Set<String> = [
  "a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with",
]

func isCommonWord(_ word: String) -> Bool { commonWords.contains(word.lowercased()) }

/// Words that point at something said earlier. Alone they are no subject to search for.
private let pointingWords: Set<String> = ["it", "this", "that", "these", "those", "them"]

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

/// Ignores case and Latin accents, as the index does. Accents of other scripts can matter to it, so they stay.
private func foldedForComparison(_ text: String) -> String {
  let lowercased = text.lowercased()
  return needsFolding(lowercased) ? lowercased : foldedForSearch(lowercased)
}

/// Drops wordings that differ only in case, spacing or Latin accents, so they do not count towards the limit.
private func distinctQueries(_ queries: [String]) -> [String] {
  var seen = Set<String>()
  return queries.filter { query in
    seen.insert(foldedForComparison(query.split(whereSeparator: \.isWhitespace).joined(separator: " "))).inserted
  }
}

/// A repeated wording would count as a second sign of relevance, so only the first of each meaning stays.
private func distinctWordings(_ wordings: [Wording]) -> [Wording] {
  var seen = Set<WordingMeaning>()
  return wordings.filter { seen.insert($0.meaning).inserted }
}

extension Wording {
  fileprivate init(_ text: String, references: [SubjectReference]) {
    let (phrases, keywords) = phrasesAndKeywords(text)
    let meaningful = keywords.filter { !isCommonWord($0) }
    // Common words are searched only when nothing else is left.
    let hasOtherTerms = !(meaningful.isEmpty && phrases.isEmpty && references.isEmpty)
    self.init(
      references: references, phrases: phrases, keywords: hasOtherTerms ? meaningful : keywords,
      skippedWords: hasOtherTerms ? keywords.filter(isCommonWord) : [])
  }

  fileprivate init(_ query: String, packs: [SubjectPack]) {
    let (references, remainder) = subjectReferences(inQuery: query, packs: packs)
    self.init(remainder, references: references)
  }

  fileprivate var namesSubject: Bool {
    !references.isEmpty || !phrases.isEmpty
      || keywords.contains { !isCommonWord($0) && !pointingWords.contains($0.lowercased()) }
  }

  fileprivate func adding(_ filterReferences: [SubjectReference]) -> Wording {
    Wording(references: references + filterReferences, phrases: phrases, keywords: keywords, skippedWords: skippedWords)
  }
}

/// Searches a question as its subject, unless the question is a title in the library.
private func wording(_ query: String, packs: [SubjectPack], titles: () throws -> [String]) rethrows -> Wording {
  guard let question = SubjectQuestion(query) else { return Wording(query, packs: packs) }
  let subject = Wording(question.subject, packs: packs)
  guard subject.namesSubject else { return Wording(query, packs: packs) }
  guard question.isTitle(amongPlain: try titles()) else { return subject }
  // References are read from the subject alone: in "What is 1 John 4" the words "is 1" look like Isaiah 1.
  let (references, remainder) = subjectReferences(inQuery: question.subject, packs: packs)
  return Wording([question.introduction, remainder, question.ending].joined(separator: " "), references: references)
}

extension Store {
  func searchRequest(_ queries: [String], filters: SearchFilters = SearchFilters()) throws -> SearchRequest {
    let queries = distinctQueries(queries)
    guard !queries.isEmpty else { throw LibraryError(.invalidSearch) }
    guard queries.count <= maxWordings else {
      throw LibraryError(.invalidToolRequest, "Use at most \(maxWordings - 1) other_wordings.")
    }
    let packs = try enabledSubjectPacks()
    let filterReferences =
      filters.reference.isEmpty ? [] : try requestedReferences(filters.reference, packs: packs)
    var normalized = filters
    normalized.author = foldedForMatching(filters.author.trimmingCharacters(in: .whitespaces))
    normalized.folder = foldedForMatching(filters.folder)
    if !filters.sourceID.isEmpty { normalized.sourceID = try validatedSourceID(filters.sourceID) }
    var knownTitles: [String]?
    let wordings = try queries.map { query in
      let wording = try wording(query, packs: packs) {
        let titles = try knownTitles ?? plainTitles(normalized)
        knownTitles = titles
        return titles
      }.adding(filterReferences)
      guard wording.terms.count <= maxTermsPerWording, !(wording.terms.isEmpty && wording.references.isEmpty)
      else { throw LibraryError(.invalidSearch) }
      return wording
    }
    return SearchRequest(wordings: distinctWordings(wordings), filters: normalized)
  }
}
