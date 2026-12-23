import Foundation

// A quoted sentence can start on one page and end on the next, where no single page matches it.

/// Shorter phrases are terms that appear elsewhere, and their halves would match too many pages.
private let minimumPhraseWords = 4
private let maxCandidatePages = 500
private let excerptBesidesPhrase = 60

extension Store {
  /// The pages on which a quoted phrase starts when it ends on the next, in library order.
  /// Wherever the break falls, one page holds the first or the last half of the phrase whole.
  func pagesStartingPhrase(_ request: SearchRequest) throws -> [RankedPage] {
    var pages = [RankedPage]()
    var seenTexts = Set<String>()
    for (wordingIndex, wording) in request.wordings.enumerated() where wording.references.isEmpty {
      for (phraseIndex, phrase) in wording.phrases.enumerated() {
        let words = foldedForSearch(phrase.joined(separator: " ")).split(separator: " ").map(String.init)
        guard words.count >= minimumPhraseWords else { continue }
        var otherPhrases = wording.phrases
        otherPhrases.remove(at: phraseIndex)
        let otherTerms = wording.keywords + otherPhrases.map { $0.joined(separator: " ") }
        let half = (words.count + 1) / 2
        let candidates = try pagePairs(matching: Array(words.prefix(half)), onFirstPage: true, request.filters)
          + pagePairs(matching: Array(words.dropFirst(half)), onFirstPage: false, request.filters)
        let letters = lettersAndNumbers(phrase.joined())
        for pair in candidates where !seenTexts.contains(pair.textID) {
          guard
            let joined = textAcrossPageBreak(
              pair.text, pair.nextText, heads: storedHeadingKeys(pair.runningHeads), reach: phrase.joined(separator: " ").count * 2),
            lettersAndNumbers(joined).contains(letters),
            otherTerms.allSatisfy({ rangeOfWordForm($0, in: pair.text + "\n" + pair.nextText + "\n" + pair.titleKeywords) != nil })
          else { continue }
          seenTexts.insert(pair.textID)
          pages.append(
            RankedPage(startingPhraseOn: pair.page, sourceID: pair.sourceID, textID: pair.textID, wordingIndex: wordingIndex))
        }
      }
    }
    return pages
  }

  private struct PagePair {
    let sourceID: String
    let path: String
    let page: Int
    let textID: String
    let text: String
    let nextText: String
    let runningHeads: String
    let titleKeywords: String
  }

  private func pagePairs(matching words: [String], onFirstPage: Bool, _ filters: SearchFilters) throws -> [PagePair] {
    var parameters = SQLParameters()
    let expression = parameters.placeholder(searchTerm(for: words, in: .text))
    let conditions = ["1"] + documentConditions(filters, &parameters)
    let (matched, other) = onFirstPage ? ("first", "second") : ("second", "first")
    return try run(
      """
      SELECT first.source_id, first.page, first.text_id, first_text.body, second_text.body,
          d.running_heads, d.title_keywords, d.path
      FROM (SELECT rowid AS text_id FROM text_search WHERE text_search MATCH \(expression)) found
      CROSS JOIN document_pages \(matched) ON \(matched).text_id=found.text_id
      CROSS JOIN (SELECT * FROM documents WHERE \(conditions.joined(separator: " AND "))) d ON d.source_id=\(matched).source_id
      CROSS JOIN document_pages \(other)
          ON \(other).source_id=\(matched).source_id AND \(other).page=\(matched).page\(onFirstPage ? "+1" : "-1")
      CROSS JOIN text_search first_text ON first_text.rowid=first.text_id
      CROSS JOIN text_search second_text ON second_text.rowid=second.text_id
      LIMIT \(maxCandidatePages)
      """, parameters.values
    ).map {
      PagePair(
        sourceID: $0[0], path: $0[7], page: Int($0[1]) ?? 1, textID: $0[2], text: $0[3], nextText: $0[4], runningHeads: $0[5],
        titleKeywords: $0[6])
    }.sorted { ($0.path, $0.page) < ($1.path, $1.page) }
  }

  func passageAcrossPageBreak(_ page: RankedPage, _ wording: Wording) throws -> String {
    let nextText = try run(
      """
      SELECT t.body FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
      WHERE p.source_id=? AND p.page=CAST(? AS INTEGER)
      """, [page.sourceID, String(page.page + 1)]
    ).first?.first ?? ""
    let phraseLength = wording.phrases.map { $0.joined(separator: " ").count }.max() ?? 0
    let text = textAcrossPageBreak(
      try pageText(page.textID), nextText, heads: try runningHeadLines(ofBook: page.sourceID),
      reach: phraseLength + excerptBesidesPhrase)
    return "… " + (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ") + " …"
  }
}
