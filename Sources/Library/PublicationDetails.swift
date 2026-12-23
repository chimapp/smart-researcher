import Foundation

// Who wrote and published a file, as the file itself states it. A detail that is not stated stays empty, and the
// date a PDF was made is never used, because it says nothing about when the work was published.

struct PublicationDetails: Equatable {
  var author = ""
  var publisher = ""
  var year = ""
  /// Only when the work first appeared in an earlier year.
  var firstPublishedYear = ""

  /// Keeps what is known and takes the rest from another source.
  func filled(from other: PublicationDetails) -> PublicationDetails {
    var details = self
    if author.isEmpty { details.author = other.author }
    if publisher.isEmpty { details.publisher = other.publisher }
    if year.isEmpty { (details.year, details.firstPublishedYear) = (other.year, other.firstPublishedYear) }
    return details
  }
}

/// Names that software fills in for whoever made the file.
private let placeholderAuthors: Set<String> = [
  "user", "admin", "administrator", "owner", "author", "unknown", "unknown author", "none", "n/a", "default", "pc", "hp",
  "dell", "acer", "asus", "lenovo", "microsoft office user", "office user", "windows user", "microsoft",
]

/// Author names without the separators and computer names that software leaves in PDF and Word files.
func cleanedAuthor(_ embedded: String) -> String {
  embedded.split(whereSeparator: { ";；".contains($0) })
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，"))) }
    .filter { !$0.isEmpty && !placeholderAuthors.contains($0.lowercased()) }
    .joined(separator: "; ")
}

/// Empty for a title that only names the document the PDF was printed from.
func cleanedTitle(_ embedded: String) -> String {
  let isPrintJob = ["Microsoft Word - ", "Microsoft PowerPoint - "].contains { embedded.hasPrefix($0) }
  return isPrintJob || ["untitled", "untitled document"].contains(embedded.lowercased()) ? "" : embedded
}

private let pagesWithDetails = 12
private let yearPattern = #"(?<!\d)(1[5-9]\d\d|20\d\d)(?!\d)"#

private func expression(_ pattern: String) -> NSRegularExpression {
  try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
}

private func captures(_ expression: NSRegularExpression, in text: String) -> [String] {
  expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
    Range($0.range(at: $0.numberOfRanges - 1), in: text).map { String(text[$0]) }
  }
}

/// A copyright page has at least two of these; ordinary text about copyright rarely does.
private let copyrightPageSigns = [
  #"(?:©|\(c\)|copyright)[^\n]{0,80}\d{4}"#, #"\bISBN\b|\bISSN\b"#,
  #"all rights reserved"#, #"(?:first|originally) published"#, #"published (?:in [^\n]{1,40} )?by"#,
  #"library of congress|catalogu?ing[- ]in[- ]publication|catalogue record"#,
].map(expression)

private let anyYear = expression(yearPattern)
private let copyrightMark = expression(#"©|\(c\)"#)
private let copyrightWord = expression(#"©|\(c\)|\bcopyright\b"#)
/// Copyright lines about quoted Bibles, pictures and the law itself, not about the work.
private let otherCopyright = expression(#"\b(?:quotations?|scripture|bible|photo\w*|images?|cover|illustrations?|maps?|act)\b"#)
private let firstPublished = expression(
  #"(?:first published|originally published|first edition)(?:\D|(?<!\d)\d{1,2}(?!\d)){0,80}?"# + yearPattern)
private let laterEdition = expression(
  #"\b(?:this|second|third|fourth|fifth|sixth|seventh|revised|new|paperback|\d+(?:st|nd|rd|th))"#
    + #"\s(?:\w+\s){0,2}?edition\b((?:\D){0,60}"# + yearPattern + ")")
/// Publishers date their electronic copies too, but the work is cited by its printed edition.
private let electronicCopy = expression(#"e-?library|e-?book|digital|electronic|kindle|reprint"#)
private let publishedInYear = expression(#"\bpublished\D{0,60}"# + yearPattern)

private let cataloguePublisher = expression(
  #"\bdescription:.{0,120}?\s:\s([^:|,\[\]]{2,60}),\s*(?:\[|©|c|copyright\s)*\d{4}"#)
private let publishedBy = expression(
  #"\bpublished\s(?:[^.©]{0,60}?\s)?by\s(?:the\s)?([^\n,;(©]{2,80})"#)
private let imprintLine = try! NSRegularExpression(
  pattern: #"(?m)^[ \t]*((?:(?:\p{Lu}[\p{L}\p{N}&.'’-]*|&|of|and|the|for|de)[ \t]){1,6}(?:Press|PRESS|Publishing|PUBLISHING"#
    + #"|Publishers|PUBLISHERS|Publications|PUBLICATIONS|Books|BOOKS|Verlag|VERLAG)"#
    + #"(?:,?[ \t](?:Plc|PLC|Ltd|Limited|Inc|LLC|Group|Company))*\.?)[ \t]*$"#)
private let companySuffix = expression(#"[,\s]+(?:plc|ltd|limited|inc|llc|gmbh)\b\.?\s*$"#)
private let endOfPublisher = expression(#"(?<=\w{3})\.\s.*$|\s(?:on behalf of|in association with|in \d{4})\b.*$"#)

private let catalogueAuthor = expression(#"\bnames:\s([^,.|:]{2,40}),\s([^,.|:]{2,40}\.?),[^|]{0,30}?\b(?:author|editor)\b"#)
private let assertedAuthor = expression(#"\bright of (.{3,80}?) to be identified as (?:the )?(?:author|editor)"#)

private func years(in text: String) -> [Int] {
  let nextYear = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
  return captures(anyYear, in: text).compactMap(Int.init).filter { $0 <= nextYear }
}

/// The year of the first copyright line about the work itself.
private func copyrightYear(inLines lines: [String]) -> Int? {
  for (index, line) in lines.enumerated() where !captures(copyrightWord, in: line).isEmpty {
    var statement = line
    if years(in: line).isEmpty, !captures(copyrightMark, in: line).isEmpty, index + 1 < lines.count {
      statement += " " + lines[index + 1]
    }
    let context = (index > 0 ? lines[index - 1] + " " : "") + statement
    if captures(otherCopyright, in: context).isEmpty, let year = years(in: statement).max() { return year }
  }
  return nil
}

private func trimmedPublisher(_ name: String) -> String {
  var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
  for ending in [endOfPublisher, companySuffix] {
    trimmed = ending.stringByReplacingMatches(
      in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed), withTemplate: "")
  }
  return trimmed.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,")))
}

private func publisher(on page: String, flattened: String) -> String {
  let candidates = captures(cataloguePublisher, in: flattened) + captures(publishedBy, in: page) + captures(imprintLine, in: page)
  return candidates.map(trimmedPublisher)
    .first { $0.count > 1 && $0.count <= 60 && $0.first.map { $0.isUppercase || !$0.isASCII } == true } ?? ""
}

private func author(statedIn flattened: String) -> String {
  let range = NSRange(flattened.startIndex..., in: flattened)
  if let names = catalogueAuthor.firstMatch(in: flattened, range: range),
    let family = Range(names.range(at: 1), in: flattened), let given = Range(names.range(at: 2), in: flattened)
  {
    return "\(flattened[given]) \(flattened[family])"
  }
  return captures(assertedAuthor, in: flattened).first ?? ""
}

/// Reads the copyright page, when there is one near the front.
func detailsOnCopyrightPage(inPages pages: [String]) -> PublicationDetails {
  var best: (page: String, signs: Int)?
  for page in pages.prefix(pagesWithDetails) {
    let signs = copyrightPageSigns.filter { $0.firstMatch(in: page, range: NSRange(page.startIndex..., in: page)) != nil }.count
    if signs >= 2 && signs > best?.signs ?? 0 { best = (page, signs) }
  }
  guard let page = best?.page else { return PublicationDetails() }
  let lines = page.split(whereSeparator: \.isNewline).map(String.init)
  let flattened = page.split(whereSeparator: \.isWhitespace).joined(separator: " ")

  let firstYear = captures(firstPublished, in: flattened).flatMap(years).min()
  let editionYear = laterEdition.matches(in: flattened, range: NSRange(flattened.startIndex..., in: flattened))
    .compactMap { Range($0.range(at: 1), in: flattened).map { String(flattened[$0]) } }
    .filter { captures(electronicCopy, in: $0).isEmpty }.flatMap(years).max()
  let statedYear = editionYear ?? copyrightYear(inLines: lines) ?? firstYear
    ?? captures(publishedInYear, in: flattened).flatMap(years).first
  let year = statedYear.map { max($0, firstYear ?? $0) }

  return PublicationDetails(
    author: author(statedIn: flattened), publisher: publisher(on: page, flattened: flattened),
    year: year.map(String.init) ?? "",
    firstPublishedYear: firstYear.flatMap { $0 == year ? nil : String($0) } ?? "")
}

extension Extraction {
  /// The copyright page names the edition better than the year an e-book file was made.
  var publicationDetails: PublicationDetails {
    let stated = detailsOnCopyrightPage(inPages: pages)
    var details = PublicationDetails(author: cleanedAuthor(embeddedAuthor), publisher: embeddedPublisher).filled(from: stated)
    if details.year.isEmpty { details.year = years(in: embeddedDate).first.map(String.init) ?? "" }
    return details
  }
}

func titleKeywords(filename: String, title: String, author: String) -> String {
  ([filename] + [title, author].filter { !$0.isEmpty && $0 != filename }).joined(separator: " ")
}

extension Store {
  /// Caller holds a transaction. Completes a file whose copyright page was read later than the file itself.
  func updatePublicationDetails(of sourceID: String) throws {
    guard
      let row = try run(
        """
        SELECT path,title,author,publisher,published_year,first_published_year,title_keywords FROM documents
        WHERE source_id=?
        """, [sourceID]
      ).first
    else { return }
    let pages = try run(
      """
      SELECT t.body FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
      WHERE p.source_id=? AND p.page<=\(pagesWithDetails) ORDER BY p.page
      """, [sourceID]
    ).map { $0[0] }
    let known = PublicationDetails(author: cleanedAuthor(row[2]), publisher: row[3], year: row[4], firstPublishedYear: row[5])
    let details = known.filled(from: detailsOnCopyrightPage(inPages: pages))
    let filename = ((row[0] as NSString).lastPathComponent as NSString).deletingPathExtension
    let title = cleanedTitle(row[1]).isEmpty ? filename : row[1]
    let keywords = titleKeywords(filename: filename, title: title, author: details.author)
    try run(
      """
      UPDATE documents SET title=?,author=?,publisher=?,published_year=?,first_published_year=?,title_keywords=?,attribution=?
      WHERE source_id=?
      """,
      [title, details.author, details.publisher, details.year, details.firstPublishedYear, keywords,
       foldedForMatching(keywords), sourceID])
    if keywords != row[6] { try refreshTitleKeywords(ofDocument: sourceID) }
  }

  /// Caller holds a transaction.
  func refreshTitleKeywords(ofDocument sourceID: String) throws {
    for row in try run("SELECT DISTINCT text_id FROM document_pages WHERE source_id=?", [sourceID]) {
      try refreshTitleKeywords(ofText: row[0])
    }
  }
}
