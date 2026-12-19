import Foundation

struct Hit: Identifiable {
  let sourceID: String
  let path: String
  let title: String
  let page: Int
  let text: String
  let fileIdentity: String
  let warning: String
  var author = ""
  var otherLocationCount = 0
  var otherFilenames: [String] = []
  var citedReferences: [String] = []
  var revision = ""
  var pageLabel = ""
  var pageLabelRepeats = false
  var isRecognized = false
  var id: String { "\(sourceID):\(page)" }

  var filename: String { String(path.split(separator: "/").last ?? "") }
  var format: DocumentFormat { DocumentFormat(path: path) ?? .pdf }

  var citation: JSONObject {
    var citation: JSONObject = [
      "source_id": sourceID, "filename": filename, "unverified_title": title, "warning": warning,
    ]
    if format.hasFixedPages {
      citation["pdf_page"] = page
      if !pageLabel.isEmpty {
        citation["unverified_page_label"] = pageLabel
        if pageLabelRepeats { citation["page_label_repeats"] = true }
      }
    } else {
      citation["format"] = format.rawValue
      citation["section"] = page
      if !pageLabel.isEmpty { citation["chapter"] = pageLabel }
    }
    if !revision.isEmpty { citation["revision"] = revision }
    if isRecognized { citation["recognized_from_scan"] = true }
    if !author.isEmpty { citation["unverified_author"] = author }
    if !citedReferences.isEmpty { citation["cites_as"] = citedReferences }
    if otherLocationCount > 0 {
      citation["same_text_elsewhere"] =
        ["count": otherLocationCount, "filenames": otherFilenames] as JSONObject
    }
    return citation
  }
}

/// A short fingerprint of the exact file bytes, so a citation names the revision it came from.
func revisionLabel(_ sha256: String) -> String { String(sha256.prefix(12)) }

private struct PageLocation {
  let sourceID: String
  let path: String
  let title: String
  let page: Int
  let fileIdentity: String
  let warning: String
  let documentSHA256: String
  let titleKeywords: String
  let author: String
  let pageLabel: String
  let pageLabelRepeats: Bool
  let isRecognized: Bool

  init(_ row: Store.Row) {
    sourceID = row[0]
    path = row[1]
    title = row[2]
    page = Int(row[3]) ?? 1
    fileIdentity = row[4]
    warning = row[5]
    documentSHA256 = row[6]
    titleKeywords = row[7].lowercased()
    author = row[8]
    pageLabel = row[9]
    pageLabelRepeats = !pageLabel.isEmpty && (Int(row[10]) ?? 0) > 1
    isRecognized = row[11] == "1"
  }
}

struct SearchFilters {
  var folder = ""
  var author = ""
  var reference = ""
}

let hitsPerPage = 6
/// Deep paging re-ranks a larger candidate set, so it is capped to keep each request fast.
let maxSearchOffset = 60

struct SearchResult {
  var hits: [Hit] = []
  var nextOffset: Int?
  var skippedUnavailable = false
  var moreResults = false
  var referenceFilter: [String] = []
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

private struct SQLParameters {
  private(set) var values: [String] = []

  mutating func placeholder(_ value: String) -> String {
    values.append(value)
    return "?\(values.count)"
  }
}

private let excerptRadius = 260

private func excerpt(of body: String, around citedAs: String) -> String {
  let flattened = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
private func excerptShowingTerms(snippet: String, body: String, terms: [String]) -> String {
  let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  guard !terms.isEmpty, !terms.contains(where: { snippet.range(of: $0, options: options) != nil })
  else { return snippet }
  let flattened = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  guard let found = terms.lazy.compactMap({ flattened.range(of: $0, options: options) }).first
  else { return snippet }
  return excerpt(of: flattened, around: String(flattened[found]))
}

/// Finds a term, or for an English word another form of it, such as "condition" for "conditions".
private func rangeOfWordForm(_ term: String, in text: String) -> Range<String.Index>? {
  let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  guard term.unicodeScalars.allSatisfy({ $0.isASCII }) else { return text.range(of: term, options: options) }
  let sharedStart = term.count > 4 ? String(term.prefix(max(4, (term.count + 1) / 2))) : term
  for wordStart in [term, sharedStart] {
    if let found = text.range(of: "\\b" + NSRegularExpression.escapedPattern(for: wordStart),
      options: options.union(.regularExpression)) { return found }
  }
  return nil
}

private func excerpt(of body: String, aroundAnyOf terms: [String]) -> String {
  let flattened = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  guard let found = terms.lazy.compactMap({ rangeOfWordForm($0, in: flattened) }).first
  else { return String(flattened.prefix(excerptRadius * 2)) }
  return excerpt(of: flattened, around: String(flattened[found]))
}

private struct MatchedText {
  let textID: String
  let snippet: String
  let body: String
  let hasExactWords: Bool
}

private func validatedSourceID(_ sourceID: String) throws -> String {
  guard sourceID.count == 16, sourceID.allSatisfy(\.isHexDigit) else {
    throw LibraryError(.invalidSourceID)
  }
  return sourceID.uppercased()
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
  func search(_ query: String, filters: SearchFilters = SearchFilters(), offset: Int = 0) throws
    -> SearchResult
  {
    guard (0...maxSearchOffset).contains(offset) else { throw LibraryError(.invalidToolRequest, "Invalid cursor.") }
    let folder = try selectedFolder()
    let candidateLimit = 40 + offset
    let folderFilter = filters.folder
    let packs = try enabledSubjectPacks()
    var (references, remainder) = subjectReferences(inQuery: query, packs: packs)
    if !filters.reference.isEmpty {
      references += try requestedReferences(filters.reference, packs: packs)
    }
    let (phrases, keywords) = phrasesAndKeywords(remainder)
    let termCount = keywords.count + phrases.reduce(0) { $0 + $1.count }
    guard termCount <= 20, !(termCount == 0 && references.isEmpty) else {
      throw LibraryError(.invalidSearch)
    }
    let foldedAuthor = foldedForMatching(filters.author.trimmingCharacters(in: .whitespaces))
    var parameters = SQLParameters()
    let citationOverlap = references.map { reference in
      "(c.pack=\(parameters.placeholder(reference.pack)) AND c.work=\(parameters.placeholder(reference.work))"
        + " AND c.first_position<=CAST(\(parameters.placeholder(String(reference.lastPosition))) AS INTEGER)"
        + " AND c.last_position>=CAST(\(parameters.placeholder(String(reference.firstPosition))) AS INTEGER))"
    }.joined(separator: " OR ")
    var documentConditions = [String]()
    if !folderFilter.isEmpty {
      documentConditions.append(
        "instr(lower('/'||d.path),lower(\(parameters.placeholder(folderFilter))))>0")
    }
    if !foldedAuthor.isEmpty {
      documentConditions.append("instr(d.attribution,\(parameters.placeholder(foldedAuthor)))>0")
    }
    func restrictedToFolder(_ textIDColumn: String) -> String {
      documentConditions.isEmpty
        ? ""
        : """
        AND \(textIDColumn) IN (SELECT p.text_id FROM document_pages p
          JOIN documents d ON d.source_id=p.source_id WHERE \(documentConditions.joined(separator: " AND ")))
        """
    }
    let candidates: [(textID: String, excerpt: String)]
    if termCount == 0 {
      candidates = try run(
        """
        SELECT c.text_id, t.body, (SELECT cited_as FROM subject_citations c WHERE c.text_id=t.rowid
            AND (\(citationOverlap)) ORDER BY c.last_position-c.first_position LIMIT 1)
        FROM (SELECT c.text_id, min(c.last_position-c.first_position) AS span, count(*) AS citations
              FROM subject_citations c WHERE (\(citationOverlap)) \(restrictedToFolder("c.text_id"))
              GROUP BY c.text_id ORDER BY span, citations DESC LIMIT \(candidateLimit)) c
        JOIN text_search t ON t.rowid=c.text_id ORDER BY c.span, c.citations DESC
        """, parameters.values
      ).map { (textID: $0[0], excerpt: excerpt(of: $0[1], around: $0[2])) }
    } else {
      let terms = keywords.map { searchTerm(for: [$0]) } + phrases.map(searchTerm(for:))
      let matchExpression = parameters.placeholder(terms.joined(separator: " AND "))
      let referenceClause =
        references.isEmpty
        ? "" : "AND rowid IN (SELECT c.text_id FROM subject_citations c WHERE \(citationOverlap))"
      let exactMatches = try run(
        """
        SELECT rowid, snippet(text_search,0,'','',' … ',52), body FROM text_search
        WHERE text_search MATCH \(matchExpression) \(referenceClause) \(restrictedToFolder("rowid"))
        ORDER BY bm25(text_search,1.0,0.12,1.0,0.12) LIMIT \(candidateLimit)
        """, parameters.values
      ).map { MatchedText(textID: $0[0], snippet: $0[1], body: $0[2], hasExactWords: true) }
      var wordFormMatches = [MatchedText]()
      if exactMatches.count < candidateLimit, keywords.contains(where: { $0.unicodeScalars.allSatisfy(\.isASCII) }) {
        // Placeholders are numbered, so these come after every one the exact search used.
        let stemExpression = parameters.placeholder(
          keywords.map { "\"" + $0 + "\"" }.joined(separator: " AND "))
        let phraseClause =
          phrases.isEmpty
          ? "" : """
            AND rowid IN (SELECT rowid FROM text_search WHERE text_search MATCH \(
              parameters.placeholder(phrases.map(searchTerm(for:)).joined(separator: " AND "))))
            """
        wordFormMatches = try run(
          """
          SELECT rowid, (SELECT body FROM text_search t WHERE t.rowid=s.rowid) FROM stem_search s
          WHERE stem_search MATCH \(stemExpression)
              AND rowid NOT IN (SELECT rowid FROM text_search WHERE text_search MATCH \(matchExpression))
              \(phraseClause) \(referenceClause) \(restrictedToFolder("rowid"))
          ORDER BY bm25(stem_search,1.0,0.12) LIMIT \(candidateLimit - exactMatches.count)
          """, parameters.values
        ).map { MatchedText(textID: $0[0], snippet: "", body: $0[1], hasExactWords: false) }
      }
      candidates = try rankedAboveRunningHeadMatches(exactMatches + wordFormMatches, terms: keywords + phrases.joined())
    }

    let lowercasedKeywords = (keywords + phrases.joined()).map { $0.lowercased() }
    var result = SearchResult(referenceFilter: references.map(\.label))
    var citedWorks = Set<String>()
    var firstFromEachWork = [Hit]()
    var furtherHits = [Hit]()
    for candidate in candidates {
      let locations = try run(
        """
        SELECT d.source_id,d.path,d.title,p.page,d.file_identity,d.warning,d.sha256,d.title_keywords,
            d.author, p.page_label,
            (SELECT count(*) FROM document_pages q WHERE q.source_id=p.source_id AND q.page_label=p.page_label),
            p.recognized
        FROM document_pages p JOIN documents d ON d.source_id=p.source_id
        WHERE p.text_id=CAST(?1 AS INTEGER) AND instr(lower('/'||d.path),lower(?2))>0
            AND instr(d.attribution,?3)>0
        ORDER BY d.path, p.page LIMIT 200
        """, [candidate.textID, folderFilter, foldedAuthor]
      ).map(PageLocation.init)
      func titleMatchesQuery(_ location: PageLocation) -> Bool {
        lowercasedKeywords.contains { location.titleKeywords.contains($0) }
      }
      let preferred =
        locations.filter(titleMatchesQuery) + locations.filter { !titleMatchesQuery($0) }
      guard
        let cited = preferred.first(where: {
          (try? verifiedFile(in: folder, relativePath: $0.path, expectedIdentity: $0.fileIdentity))
            != nil
        })
      else {
        if !locations.isEmpty { result.skippedUnavailable = true }
        continue
      }
      let otherLocations = locations.filter { $0.sourceID != cited.sourceID || $0.page != cited.page }
      var hit = Hit(
        sourceID: cited.sourceID, path: cited.path, title: cited.title, page: cited.page,
        text: String(candidate.excerpt.prefix(600)), fileIdentity: cited.fileIdentity,
        warning: cited.warning)
      hit.author = cited.author
      hit.revision = revisionLabel(cited.documentSHA256)
      hit.pageLabel = cited.pageLabel
      hit.pageLabelRepeats = cited.pageLabelRepeats
      hit.isRecognized = cited.isRecognized
      hit.otherLocationCount = otherLocations.count
      hit.otherFilenames = Array(
        Set(otherLocations.map { String($0.path.split(separator: "/").last ?? "") })
      ).sorted().prefix(3).map { $0 }
      if !references.isEmpty {
        var citationParameters = parameters
        let textPlaceholder = citationParameters.placeholder(candidate.textID)
        hit.citedReferences = try run(
          """
          SELECT DISTINCT cited_as FROM subject_citations c
          WHERE c.text_id=CAST(\(textPlaceholder) AS INTEGER) AND (\(citationOverlap)) LIMIT 5
          """, citationParameters.values
        ).map { $0[0] }
      }
      let work = cited.documentSHA256.isEmpty ? cited.sourceID : cited.documentSHA256
      if citedWorks.insert(work).inserted {
        firstFromEachWork.append(hit)
      } else {
        furtherHits.append(hit)
      }
      // One extra distinct work tells us whether another page exists.
      if firstFromEachWork.count > offset + hitsPerPage { break }
    }
    let ranked = firstFromEachWork + furtherHits
    result.hits = Array(ranked.dropFirst(offset).prefix(hitsPerPage))
    let hasMore = ranked.count > offset + hitsPerPage || candidates.count == candidateLimit
    result.moreResults = hasMore
    if hasMore && offset + hitsPerPage <= maxSearchOffset { result.nextOffset = offset + hitsPerPage }
    return result
  }

  /// Keeps the order, except that pages matching a term only in a running head go last.
  /// Their excerpts leave running heads out.
  private func rankedAboveRunningHeadMatches(_ matches: [MatchedText], terms: [String]) throws
    -> [(textID: String, excerpt: String)]
  {
    var matchesInText = [(textID: String, excerpt: String)]()
    var matchesOnlyInHeads = [(textID: String, excerpt: String)]()
    for match in matches {
      let heads = Set(
        try run(
          """
          SELECT d.running_heads FROM document_pages p JOIN documents d ON d.source_id=p.source_id
          WHERE p.text_id=CAST(? AS INTEGER) AND d.running_heads!='' LIMIT 1
          """, [match.textID]
        ).first?.first?.split(separator: "\n").map(String.init) ?? [])
      guard !heads.isEmpty else {
        let shown = match.hasExactWords
          ? excerptShowingTerms(snippet: match.snippet, body: match.body, terms: terms)
          : excerpt(of: match.body, aroundAnyOf: terms)
        matchesInText.append((match.textID, shown))
        continue
      }
      let text = textWithoutRunningHeads(match.body, heads: heads)
      let headText = runningHeadText(match.body, heads: heads)
      let onlyInHeads = terms.contains {
        rangeOfWordForm($0, in: text) == nil && rangeOfWordForm($0, in: headText) != nil
      }
      let shown = (textID: match.textID, excerpt: excerpt(of: text, aroundAnyOf: terms))
      if onlyInHeads { matchesOnlyInHeads.append(shown) } else { matchesInText.append(shown) }
    }
    return matchesInText + matchesOnlyInHeads
  }

  func page(_ sourceID: String, _ pageNumber: Int) throws -> Hit {
    let folder = try selectedFolder()
    guard
      let row = try run(
        """
        SELECT d.source_id,d.path,d.title,t.body,d.file_identity,d.warning,d.sha256,p.page_label,
            (SELECT count(*) FROM document_pages q WHERE q.source_id=p.source_id AND q.page_label=p.page_label),
            p.recognized
        FROM documents d
        JOIN document_pages p ON p.source_id=d.source_id JOIN text_search t ON t.rowid=p.text_id
        WHERE d.source_id=? AND p.page=CAST(? AS INTEGER)
        """, [try validatedSourceID(sourceID), String(pageNumber)]
      ).first
    else {
      throw LibraryError(.pageUnavailable)
    }
    _ = try verifiedFile(in: folder, relativePath: row[1], expectedIdentity: row[4])
    var hit = Hit(
      sourceID: row[0], path: row[1], title: row[2], page: pageNumber, text: row[3],
      fileIdentity: row[4], warning: row[5])
    hit.revision = revisionLabel(row[6])
    hit.pageLabel = row[7]
    hit.pageLabelRepeats = !hit.pageLabel.isEmpty && (Int(row[8]) ?? 0) > 1
    hit.isRecognized = row[9] == "1"
    return hit
  }

  func verifyQuote(_ sourceID: String, _ quote: String) throws -> JSONObject {
    let folder = try selectedFolder()
    let validated = try validatedSourceID(sourceID)
    guard
      let document = try run(
        "SELECT path,file_identity,warning FROM documents WHERE source_id=?", [validated]
      ).first,
      (try? verifiedFile(in: folder, relativePath: document[0], expectedIdentity: document[1])) != nil
    else {
      return [
        "source_id": sourceID, "match": "unavailable", "exact_match": false,
        "reason": ErrorCode.sourceChanged.defaultMessage + " (\(ErrorCode.sourceChanged.rawValue))",
      ]
    }
    let pages = try run(
      """
      SELECT p.page, t.body, p.recognized FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
      WHERE p.source_id=? ORDER BY p.page
      """, [validated]
    )
    let check = checkQuote(quote, pages: pages.map { (number: Int($0[0]) ?? 0, text: $0[1]) })
    let recognizedPages = Set(pages.filter { $0[2] == "1" }.compactMap { Int($0[0]) })
    // Recognized text can misread letters, so only the page image can confirm the wording.
    let foundOnlyInScans = !check.pages.isEmpty && check.pages.allSatisfy(recognizedPages.contains)
    let outcome =
      check.pages.isEmpty ? "none" : foundOnlyInScans ? "recognized" : check.differences.isEmpty ? "exact" : "normalized"
    let isRepeated = check.pages.count > 1 || check.occurrences.count > 1
    let hasFixedPages = DocumentFormat(path: document[0])?.hasFixedPages ?? true
    // Files without fixed pages report sections, so ChatGPT never presents a section as a page.
    let occurrences = check.occurrences.map(\.json).map { occurrence -> JSONObject in
      guard !hasFixedPages else { return occurrence }
      var renamed = occurrence
      renamed["section"] = renamed.removeValue(forKey: "pdf_page")
      renamed["verbatim_text"] = renamed.removeValue(forKey: "pdf_text")
      return renamed
    }
    var result: JSONObject = [
      "source_id": sourceID, "match": outcome, "exact_match": outcome == "exact",
      hasFixedPages ? "pdf_pages" : "sections": Array(check.pages.prefix(20)), "more": check.pages.count > 20,
      "multiple": isRepeated, "occurrences": occurrences, "warning": document[2],
      "scope":
        "Single extracted pages or sections. Quote the verbatim text, not the request. A match never shows that a passage supports an interpretation.",
    ]
    if !check.differences.isEmpty { result["ignored_differences"] = check.differences.map(\.rawValue) }
    let scannedMatches = check.pages.filter(recognizedPages.contains)
    if !scannedMatches.isEmpty { result["recognized_from_scan_pages"] = Array(scannedMatches.prefix(20)) }
    return result
  }
}
