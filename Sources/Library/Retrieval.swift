import Foundation

struct Hit: Identifiable {
  let sourceID: String
  let path: String
  let title: String
  let page: Int
  let text: String
  let fileIdentity: String
  let warning: String
  var publication = PublicationDetails()
  var otherLocationCount = 0
  var otherFilenames: [String] = []
  var citedReferences: [String] = []
  var revision = ""
  var pageLabel = ""
  var pageLabelRepeats = false
  var isRecognized = false
  /// Pages of this book that mention the search, or nil for a hit that is not a search result.
  var matchingPages: Int?
  var matchingPagesIsMinimum = false
  /// A quoted phrase starts on this page and ends on the next.
  var continuesOnNextPage = false
  /// The searched word this page lacks, when it is only a partial match.
  var missingWord = ""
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
    for (name, value) in [
      ("author", publication.author), ("publisher", publication.publisher), ("year", publication.year),
      ("first_published", publication.firstPublishedYear),
    ] where !value.isEmpty { citation["unverified_" + name] = value }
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

func validatedSourceID(_ sourceID: String) throws -> String {
  guard sourceID.count == 16, sourceID.allSatisfy(\.isHexDigit) else {
    throw LibraryError(.invalidSourceID)
  }
  return sourceID.uppercased()
}

extension Store {
  func page(_ sourceID: String, _ pageNumber: Int) throws -> Hit {
    let folder = try selectedFolder()
    guard
      let row = try run(
        """
        SELECT d.source_id,d.path,d.title,t.body,d.file_identity,d.warning,d.sha256,p.page_label,
            (SELECT count(*) FROM document_pages q WHERE q.source_id=p.source_id AND q.page_label=p.page_label),
            p.recognized, d.author, d.publisher, d.published_year, d.first_published_year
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
    hit.publication = PublicationDetails(author: row[10], publisher: row[11], year: row[12], firstPublishedYear: row[13])
    return hit
  }

  func verifyQuote(_ sourceID: String, _ quote: String) throws -> JSONObject {
    let folder = try selectedFolder()
    let validated = try validatedSourceID(sourceID)
    guard
      let document = try run(
        "SELECT path,file_identity,warning,running_heads FROM documents WHERE source_id=?", [validated]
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
    let check = checkQuote(
      quote, pages: pages.map { (number: Int($0[0]) ?? 0, text: $0[1]) }, runningHeads: storedHeadingKeys(document[3]))
    let recognizedPages = Set(pages.filter { $0[2] == "1" }.compactMap { Int($0[0]) })
    // Recognized text can misread letters, so only the page image can confirm the wording.
    let runsOverPageBreak = check.occurrences.contains(where: \.continuesOnNextPage)
    let scannedMatches = check.pages.filter {
      recognizedPages.contains($0) || (runsOverPageBreak && recognizedPages.contains($0 + 1))
    }
    let foundOnlyInScans = !check.pages.isEmpty && scannedMatches.count == check.pages.count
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
      "multiple": isRepeated, "occurrences": occurrences,
    ]
    if !document[2].isEmpty { result["warning"] = document[2] }
    if !check.differences.isEmpty { result["ignored_differences"] = check.differences.map(\.rawValue) }
    if !scannedMatches.isEmpty { result["recognized_from_scan_pages"] = Array(scannedMatches.prefix(20)) }
    return result
  }
}
