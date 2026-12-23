import Foundation

// Everything a tool returns is read by ChatGPT, so responses are kept small and hold only what differs from normal.

let maxSearchResponseBytes = 4500
let maxQuoteResponseBytes = 6000
/// The first passages are the likeliest to be quoted, and a fuller excerpt there saves reading the page.
private let longExcerpts = 3
private let excerptByteSteps = [(first: 650, rest: 160), (first: 400, rest: 120), (first: 250, rest: 120), (first: 120, rest: 120)]

func encoded(_ payload: JSONObject) throws -> Data {
  try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
}

private func shortenedFilename(_ filename: String, toBytes limit: Int) -> String {
  guard filename.utf8.count > limit else { return filename }
  let suffix = "." + (filename as NSString).pathExtension
  return shortened((filename as NSString).deletingPathExtension, toBytes: limit - suffix.utf8.count) + suffix
}

extension Hit {
  private var locationInFile: JSONObject {
    guard format.hasFixedPages else { return ["section": page] }
    return ["pdf_page": page]
  }

  private var matchSummary: JSONObject {
    var summary = locationInFile
    summary["source_id"] = sourceID
    if let matchingPages {
      summary[matchingPagesIsMinimum ? "matching_pages_at_least" : "matching_pages"] = matchingPages
    }
    if !missingWord.isEmpty { summary["missing_word"] = missingWord }
    if continuesOnNextPage { summary["continues_on_next_page"] = true }
    return summary
  }

  /// One line of the book list.
  var bookSummary: JSONObject {
    var summary = matchSummary
    summary["filename"] = shortenedFilename(filename, toBytes: 100)
    return summary
  }

  /// A book's title, author and warning are given once, with its first passage.
  func passageSummary(excerptBytes: Int, terms: [String], withDetails: Bool, isFirstOfBook: Bool) -> JSONObject {
    var summary = matchSummary
    summary["filename"] = shortenedFilename(filename, toBytes: withDetails ? 160 : 100)
    summary["excerpt"] = shortened(text, toBytes: excerptBytes, around: terms)
    if isRecognized { summary["recognized_from_scan"] = true }
    guard withDetails else { return summary }
    if isFirstOfBook, title != (filename as NSString).deletingPathExtension && title != filename {
      summary["unverified_title"] = shortened(title, toBytes: 120)
    }
    if isFirstOfBook, !publication.author.isEmpty { summary["unverified_author"] = shortened(publication.author, toBytes: 80) }
    if isFirstOfBook, !warning.isEmpty { summary["warning"] = warning }
    if !pageLabel.isEmpty {
      if format.hasFixedPages {
        summary["unverified_page_label"] = shortened(pageLabel, toBytes: 40)
        if pageLabelRepeats { summary["page_label_repeats"] = true }
      } else {
        summary["chapter"] = shortened(pageLabel, toBytes: 80)
      }
    }
    if !citedReferences.isEmpty { summary["cites_as"] = citedReferences.map { shortened($0, toBytes: 60) } }
    if otherLocationCount > 0 {
      summary["same_text_elsewhere"] =
        ["count": otherLocationCount, "filenames": otherFilenames.map { shortenedFilename($0, toBytes: 60) }] as JSONObject
    }
    return summary
  }
}

/// Library totals, plus only those exclusions and states that are out of the ordinary.
private func notableCoverage(_ coverage: JSONObject) -> JSONObject {
  coverage.filter { name, value in
    switch name {
    case "total_files", "searchable_files", "last_scan": true
    case "scan_status": value as? String != "ready"
    default: value as? Int != 0
    }
  }
}

/// Fits the size limit by listing fewer further books first, then shortening passages.
/// Source IDs and page numbers always stay, and next_cursor continues from the first book left out.
func searchResponse(_ search: SearchResult, terms: [String], referenceLabels: [String], coverage: JSONObject) throws
  -> JSONObject
{
  var response: JSONObject = ["matching_books": search.matchingBooks, "coverage": notableCoverage(coverage)]
  if let matchingPages = search.matchingPages { response["matching_pages"] = matchingPages }
  if search.partialMatchBooks > 0 { response["partial_match_books"] = search.partialMatchBooks }
  if search.skippedUnavailable { response["unavailable_hits"] = true }
  if !referenceLabels.isEmpty { response["reference_filter"] = referenceLabels }
  for (step, excerptBytes) in excerptByteSteps.enumerated() {
    var describedBooks = Set<String>()
    response["matches"] = search.hits.enumerated().map { place, hit in
      hit.passageSummary(
        excerptBytes: place < longExcerpts ? excerptBytes.first : excerptBytes.rest, terms: terms,
        withDetails: step < excerptByteSteps.count - 1, isFirstOfBook: describedBooks.insert(hit.sourceID).inserted)
    }
    var otherBooks = search.otherBooks.map(\.bookSummary)
    while true {
      response["other_books"] = otherBooks.isEmpty ? nil : otherBooks
      let nextOffset =
        otherBooks.count < search.otherBooks.count ? search.otherBookOffsets[otherBooks.count] : search.nextOffset
      response["next_cursor"] = nextOffset.map(String.init)
      if try encoded(response).count <= maxSearchResponseBytes { return response }
      if otherBooks.isEmpty { break }
      otherBooks.removeLast()
    }
  }
  return response
}

private func withShorterContext(_ check: JSONObject, characters: Int) -> JSONObject {
  guard let first = (check["occurrences"] as? [JSONObject])?.first else { return check }
  var check = check
  var occurrence = first
  occurrence["text_before"] = characters == 0 ? nil : (first["text_before"] as? String).map { String($0.suffix(characters)) }
  occurrence["text_after"] = characters == 0 ? nil : (first["text_after"] as? String).map { String($0.prefix(characters)) }
  check["occurrences"] = [occurrence]
  return check
}

/// Fits the size limit by trimming surrounding text first; quotes that still do not fit are named as not checked.
func quoteResponse(_ checks: [JSONObject]) throws -> JSONObject {
  func response(_ shown: [JSONObject]) -> JSONObject {
    var response: JSONObject = ["results": shown]
    if shown.count < checks.count { response["not_checked"] = Array(shown.count + 1...checks.count) }
    return response
  }
  for shown in [checks, checks.map { withShorterContext($0, characters: 40) }]
  where try encoded(response(shown)).count <= maxQuoteResponseBytes { return response(shown) }
  var shown = checks.map { withShorterContext($0, characters: 0) }
  while shown.count > 1, try encoded(response(shown)).count > maxQuoteResponseBytes { shown.removeLast() }
  return response(shown)
}
