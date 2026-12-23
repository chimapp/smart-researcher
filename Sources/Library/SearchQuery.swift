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
  return (phrases, remainder.split { !$0.isLetter && !$0.isNumber }.map(String.init))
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

extension Store {
  func searchRequest(_ queries: [String], filters: SearchFilters = SearchFilters()) throws -> SearchRequest {
    guard (1...maxWordings).contains(queries.count) else { throw LibraryError(.invalidSearch) }
    let packs = try enabledSubjectPacks()
    let filterReferences =
      filters.reference.isEmpty ? [] : try requestedReferences(filters.reference, packs: packs)
    let wordings = try queries.map { query in
      let (references, remainder) = subjectReferences(inQuery: query, packs: packs)
      let (phrases, keywords) = phrasesAndKeywords(remainder)
      let wording = Wording(references: references + filterReferences, phrases: phrases, keywords: keywords)
      guard wording.terms.count <= maxTermsPerWording, !(wording.terms.isEmpty && wording.references.isEmpty)
      else { throw LibraryError(.invalidSearch) }
      return wording
    }
    var normalized = filters
    normalized.author = foldedForMatching(filters.author.trimmingCharacters(in: .whitespaces))
    if !filters.sourceID.isEmpty { normalized.sourceID = try validatedSourceID(filters.sourceID) }
    return SearchRequest(wordings: wordings, filters: normalized)
  }
}
