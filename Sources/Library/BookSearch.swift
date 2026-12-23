import Foundation

private struct PageLocation {
  let sourceID: String
  let path: String
  let title: String
  let page: Int
  let fileIdentity: String
  let warning: String
  let documentSHA256: String
  let titleKeywords: String
  let pageLabel: String
  let pageLabelRepeats: Bool
  let isRecognized: Bool
  let publication: PublicationDetails

  init(_ row: Store.Row) {
    sourceID = row[0]
    path = row[1]
    title = row[2]
    page = Int(row[3]) ?? 1
    fileIdentity = row[4]
    warning = row[5]
    documentSHA256 = row[6]
    titleKeywords = row[7].lowercased()
    pageLabel = row[9]
    pageLabelRepeats = !pageLabel.isEmpty && (Int(row[10]) ?? 0) > 1
    isRecognized = row[11] == "1"
    publication = PublicationDetails(author: row[8], publisher: row[12], year: row[13], firstPublishedYear: row[14])
  }
}

let passagesPerSearch = 6
let otherBooksPerSearch = 10
/// Partial matches are looked for only when fewer books than this match every word.
private let enoughFullMatches = 6
private let partialMatchKeywordCounts = 3...8
/// Checking running heads means reading page text, so each search checks a bounded number of pages.
private let maxBooksCheckedForRunningHeads = 100
private let maxPagesCheckedForRunningHeads = 1500
private let minPagesCheckedPerBook = 20

/// A lower order is a better match. Each kind of match fills one whole-number step.
private enum MatchKind {
  static let exactWords = 0.0
  static let wordForms = 1.0
  /// Full matches in reference lists and book indexes, which name a subject without discussing it.
  static let inReferenceLists = 2.0
  static let onlyInRunningHeads = 3.0
  static let partial = 4.0
}

/// How far each sign can move a match within its kind. The rest is the relevance score.
private enum Weight {
  static let wordsApart = 0.3
  static let foundByFewerWordings = 0.2
  static let fewerStrongPages = 0.2
  /// Keeps the weakest match below the next kind.
  static let withinKind = 0.999
}

private let strongPagesPerBook = 3

struct RankedPage {
  let sourceID: String
  let textID: String
  let page: Int
  var order: Double
  let wordingIndex: Int
  let missingWord: String
  var isInText: Bool
  var continuesOnNextPage = false

  fileprivate init(_ row: ArraySlice<String>) {
    let columns = Array(row)
    sourceID = columns[0]
    textID = columns[1]
    page = Int(columns[2]) ?? 1
    order = Double(columns[3]) ?? MatchKind.partial
    wordingIndex = Int(columns[4]) ?? 0
    missingWord = columns[5]
    isInText = (Int(columns[6]) ?? 0) > 0
  }

  /// A page whose last words begin a quoted phrase that ends on the next page.
  init(startingPhraseOn page: Int, sourceID: String, textID: String, wordingIndex: Int) {
    self.sourceID = sourceID
    self.textID = textID
    self.page = page
    self.wordingIndex = wordingIndex
    order = MatchKind.exactWords
    missingWord = ""
    isInText = true
    continuesOnNextPage = true
  }
}

/// A book's repeated lines, and the searched terms that appear in them.
private struct RunningHeads {
  let lines: Set<String>
  let terms: Set<String>
}

struct RankedBook {
  var bestPage: RankedPage
  var matchingPages: Int
  fileprivate var order = 0.0
  var matchingPagesIsMinimum = false
  var isPartialMatch: Bool { !bestPage.missingWord.isEmpty }
}

/// Every matching book in a fixed order, so paging never repeats or skips one.
struct RankedBooks {
  let request: SearchRequest
  var books: [RankedBook]
  var fullMatchCount: Int { books.prefix { !$0.isPartialMatch }.count }
}

struct SearchResult {
  var hits: [Hit] = []
  /// Further books, listed by their best page without a passage.
  var otherBooks: [Hit] = []
  var matchingBooks = 0
  var partialMatchBooks = 0
  /// Set when the search was limited to one book.
  var matchingPages: Int?
  var nextOffset: Int?
  /// Where each listed book stands, so a caller that drops some can continue from the first dropped.
  var otherBookOffsets: [Int] = []
  var skippedUnavailable = false
}

/// Conditions on `documents` that keep only what the filters allow.
func documentConditions(_ filters: SearchFilters, _ parameters: inout SQLParameters) -> [String] {
  var conditions = [String]()
  if !filters.folder.isEmpty {
    conditions.append("instr(folded_for_matching('/'||path),\(parameters.placeholder(filters.folder)))>0")
  }
  if !filters.author.isEmpty { conditions.append("instr(attribution,\(parameters.placeholder(filters.author)))>0") }
  if !filters.sourceID.isEmpty { conditions.append("source_id=\(parameters.placeholder(filters.sourceID))") }
  return conditions
}

/// Ranks matching pages once into a temporary table, from which books are grouped and pages listed.
private struct PageRanking {
  private let table: String
  private let isPartial: Bool
  private let wordingCount: Int
  private let isFiltered: Bool
  private var parameters = SQLParameters()
  private var tables = [String]()
  private var matches = [String]()

  init(_ request: SearchRequest, partial: Bool) {
    isPartial = partial
    wordingCount = request.wordings.count
    table = partial ? "partial_pages" : "ranked_pages"
    let filters = request.filters
    isFiltered = !(filters.folder.isEmpty && filters.author.isEmpty && filters.sourceID.isEmpty)
    addAllowedDocuments(request)
    for (index, wording) in request.wordings.enumerated() {
      if partial { addPartialMatches(wording, index) } else { addFullMatches(wording, index) }
    }
  }

  var isEmpty: Bool { matches.isEmpty }

  /// Partial matches in lists follow the other partial matches.
  private var orderInReferenceList: String {
    isPartial ? "\(agreedOrder)+1" : "\(MatchKind.inReferenceLists)+(\(agreedOrder))/\(MatchKind.inReferenceLists)"
  }

  /// Moves a page up within its kind the more wordings find it.
  private var agreedOrder: String {
    guard wordingCount > 1 else { return "match_order" }
    let kind = "CAST(match_order AS INTEGER)"
    return "\(kind)+\(Weight.withinKind)*(\(1 - Weight.foundByFewerWordings)*(match_order-\(kind))"
      + "+\(Weight.foundByFewerWordings)*(1-(wordings-1.0)/\(wordingCount - 1)))"
  }

  private mutating func addAllowedDocuments(_ request: SearchRequest) {
    let conditions = ["1"] + documentConditions(request.filters, &parameters)
    let titleMatches = Set(request.wordings.flatMap(\.terms).map { $0.lowercased() }).sorted().map {
      "instr(lower(title_keywords),\(parameters.placeholder($0)))>0"
    }
    let titleOrder = titleMatches.isEmpty ? "" : "(\(titleMatches.joined(separator: " OR "))) DESC, "
    tables.append(
      """
      allowed AS MATERIALIZED (
        SELECT source_id, row_number() OVER (ORDER BY \(titleOrder)path) AS preference
        FROM documents WHERE \(conditions.joined(separator: " AND ")))
      """)
  }

  private mutating func citationOverlap(_ references: [SubjectReference]) -> String {
    references.map { reference in
      "(c.pack=\(parameters.placeholder(reference.pack)) AND c.work=\(parameters.placeholder(reference.work))"
        + " AND c.first_position<=CAST(\(parameters.placeholder(String(reference.lastPosition))) AS INTEGER)"
        + " AND c.last_position>=CAST(\(parameters.placeholder(String(reference.firstPosition))) AS INTEGER))"
    }.joined(separator: " OR ")
  }

  /// The unary plus on rowid makes FTS5 scan its matches once; otherwise it reruns the search for every listed page.
  private mutating func referenceCondition(_ wording: Wording) -> String {
    wording.references.isEmpty
      ? "" : "AND +rowid IN (SELECT c.text_id FROM subject_citations c WHERE \(citationOverlap(wording.references)))"
  }

  /// Leaves pages outside the filters unscored.
  private var filterCondition: String {
    isFiltered
      ? "AND +rowid IN (SELECT p.text_id FROM allowed a JOIN document_pages p ON p.source_id=a.source_id)" : ""
  }

  private mutating func phraseCondition(_ wording: Wording) -> String {
    guard !wording.phrases.isEmpty else { return "" }
    let expression = parameters.placeholder(wording.phrases.map { searchTerm(for: $0) }.joined(separator: " AND "))
    return "AND +rowid IN (SELECT rowid FROM text_search WHERE text_search MATCH \(expression))"
  }

  private mutating func addMatches(
    from index: String, named name: String, expression: String, closeTogether: String?, onlyInTitle: String, conditions: String,
    kind: Double, wordingIndex: Int, missingWord: String = ""
  ) {
    let weights = index == "text_search" ? "1.0,0.12,1.0,0.12,1.0" : "1.0,0.12"
    tables.append(
      """
      \(name) AS MATERIALIZED (
        SELECT rowid AS text_id, bm25(\(index),\(weights)) AS score
        FROM \(index) WHERE \(index) MATCH \(parameters.placeholder(expression)) \(conditions) \(filterCondition))
      """)
    let wordsApart = closeTogether.map {
      "\(Weight.wordsApart)*(text_id NOT IN (SELECT rowid FROM \(index) WHERE \(index) MATCH \(parameters.placeholder($0))))"
    }
    // Scores are scaled by the best one, so matches of different wordings can be compared.
    matches.append(
      """
      SELECT text_id, \(kind)+\(Weight.withinKind)*(\(1 - Weight.wordsApart)*(1-coalesce(score/(SELECT min(score) FROM \(name)),0))
          +\(wordsApart ?? "0")) AS match_order,
        \(wordingIndex) AS wording, \(parameters.placeholder(missingWord)) AS missing_word,
        text_id NOT IN (SELECT rowid FROM \(index) WHERE \(index) MATCH \(parameters.placeholder(onlyInTitle))) AS in_text
      FROM \(name)
      """)
  }

  private mutating func addFullMatches(_ wording: Wording, _ index: Int) {
    guard !wording.terms.isEmpty else {
      // Closest citation range first, then the page citing it most often.
      matches.append(
        """
        SELECT c.text_id, (min(c.last_position-c.first_position)*1000.0+999-min(count(*),999))/1e12 AS match_order,
          \(index) AS wording, '' AS missing_word, 1 AS in_text
        FROM subject_citations c WHERE \(citationOverlap(wording.references)) GROUP BY c.text_id
        """)
      return
    }
    let terms = wording.keywords.map { searchTerm(for: [$0]) } + wording.phrases.map { searchTerm(for: $0) }
    addMatches(
      from: "text_search", named: "exact_\(index)", expression: terms.joined(separator: " AND "),
      closeTogether: closeTogetherExpression(wording), onlyInTitle: titleOnlyExpression(wording), conditions: referenceCondition(wording), kind: MatchKind.exactWords, wordingIndex: index)
    if wording.keywords.contains(where: isASCII) {
      addMatches(
        from: "stem_search", named: "forms_\(index)", expression: stemExpression(wording.keywords),
        closeTogether: wording.keywords.count > 1 ? wordFormsCloseTogether(wording.keywords) : nil,
        onlyInTitle: titleOnlyStemExpression(wording.keywords),
        conditions: "AND +rowid NOT IN (SELECT text_id FROM exact_\(index)) " + phraseCondition(wording) + " "
          + referenceCondition(wording), kind: MatchKind.wordForms,
        wordingIndex: index)
    }
  }

  /// Leaves out one keyword at a time. Quoted phrases and references always have to match.
  private mutating func addPartialMatches(_ wording: Wording, _ index: Int) {
    let keywords = wording.keywords
    guard partialMatchKeywordCounts.contains(keywords.count), Set(keywords.map { $0.lowercased() }).count == keywords.count
    else { return }
    for (omitted, missingWord) in keywords.enumerated() {
      let remaining = keywords.enumerated().filter { $0.offset != omitted }.map(\.element)
      let usesStems = remaining.allSatisfy(isASCII)
      addMatches(
        from: usesStems ? "stem_search" : "text_search", named: "partial_\(index)_\(omitted)",
        expression: usesStems
          ? stemExpression(remaining) : remaining.map { searchTerm(for: [$0]) }.joined(separator: " AND "),
        closeTogether: usesStems
          ? wordFormsCloseTogether(remaining)
          : closeTogetherExpression(Wording(references: [], phrases: [], keywords: remaining)),
        onlyInTitle: usesStems
          ? titleOnlyStemExpression(remaining)
          : titleOnlyExpression(Wording(references: [], phrases: [], keywords: remaining)),
        conditions: phraseCondition(wording) + " " + referenceCondition(wording), kind: MatchKind.partial,
        wordingIndex: index, missingWord: missingWord)
    }
  }

  /// Nil when there is nothing to stand close to.
  private func closeTogetherExpression(_ wording: Wording) -> String? {
    let parts = wording.keywords.map { [$0] } + wording.phrases
    return parts.count > 1 ? closeTogether(parts) : nil
  }

  private func isASCII(_ word: String) -> Bool { word.unicodeScalars.allSatisfy(\.isASCII) }

  private func stemExpression(_ keywords: [String]) -> String {
    keywords.map { "\"" + $0 + "\"" }.joined(separator: " AND ")
  }

  /// Finds pages with a searched word in the title and none in the text.
  private func titleOnlyExpression(_ wording: Wording) -> String {
    let words = wording.keywords.map { [$0] } + wording.phrases
    func anyWord(in part: SearchedPart) -> String {
      "(" + words.map { searchTerm(for: $0, in: part) }.joined(separator: " OR ") + ")"
    }
    return "\(anyWord(in: .title)) NOT \(anyWord(in: .text))"
  }

  private func titleOnlyStemExpression(_ keywords: [String]) -> String {
    let anyWord = "(" + keywords.map { "\"" + $0 + "\"" }.joined(separator: " OR ") + ")"
    return "({title_keywords}: \(anyWord)) NOT ({body}: \(anyWord))"
  }

  /// Text stored once for several files counts for one of them: a title match first, then the first path.
  func rankPages(in store: Store) throws {
    try store.run("PRAGMA temp_store=MEMORY")
    try store.run("DROP TABLE IF EXISTS temp.\(table)")
    try store.run(
      """
      CREATE TEMP TABLE \(table) AS WITH \(tables.joined(separator: ",\n")),
      matched AS (\(matches.joined(separator: " UNION ALL "))),
      best AS MATERIALIZED (
        SELECT text_id, min(match_order) AS match_order, wording, missing_word, sum(in_text)>0 AS in_text,
          count(DISTINCT wording) AS wordings
        FROM matched GROUP BY text_id)
      SELECT best.text_id, CASE WHEN t.is_reference_list=0 THEN \(agreedOrder) ELSE \(orderInReferenceList) END AS match_order,
        wording, missing_word, in_text, p.source_id, p.page, a.preference, min(a.preference*1000000+p.page) AS first_location
      FROM best CROSS JOIN page_texts t ON t.id=best.text_id CROSS JOIN document_pages p ON p.text_id=best.text_id
        CROSS JOIN allowed a ON a.source_id=p.source_id
      GROUP BY best.text_id
      """, parameters.values)
  }

  /// Call after `rankPages`. A book is shown by its best page with the words in the text, if there is one.
  func books(in store: Store) throws -> [RankedBook] {
    let books = try store.run(
      """
      WITH placed AS (
        SELECT rowid AS ranked_row, source_id, in_text, match_order,
          row_number() OVER (PARTITION BY source_id ORDER BY in_text DESC, match_order, page) AS place
        FROM temp.\(table)),
      books AS (
        SELECT min(match_order) AS best_order, sum(in_text) AS matching_pages,
          group_concat(match_order) FILTER (WHERE place<=\(strongPagesPerBook) AND in_text) AS strongest,
          max(ranked_row) FILTER (WHERE place=1) AS best_row
        FROM placed GROUP BY source_id)
      SELECT p.source_id, p.text_id, p.page, best_order, p.wording, p.missing_word, p.in_text, matching_pages, strongest
      FROM books JOIN temp.\(table) p ON p.rowid=best_row ORDER BY best_order, p.preference
      """
    ).map { row in
      let page = RankedPage(row[0..<7])
      let strongest = row[8].split(separator: ",").compactMap { Double($0) }.sorted()
      return RankedBook(bestPage: page, matchingPages: Int(row[7]) ?? 0, order: bookOrder(best: page.order, strongest: strongest))
    }
    return inOrder(books, by: \.order)
  }

  /// Call after `rankPages`.
  func pages(ofBooks sourceIDs: [String], in store: Store) throws -> [RankedPage] {
    try store.run(
      """
      SELECT source_id, text_id, page, match_order, wording, missing_word, in_text FROM temp.\(table)
      WHERE source_id IN (SELECT value FROM json_each(?)) ORDER BY match_order, page
      """, [String(decoding: try JSONEncoder().encode(sourceIDs), as: UTF8.self)]
    ).map { RankedPage($0[0..<7]) }
  }
}

private func inOrder<Item>(_ items: [Item], by order: (Item) -> Double) -> [Item] {
  items.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
}

/// A book stands where its best page does, moved up within that kind when further pages are strong too.
/// Only a few pages count, so a long book gains nothing from many passing mentions.
private func bookOrder(best: Double, strongest: [Double]) -> Double {
  let kind = best.rounded(.down)
  let furtherStrength = strongest.dropFirst().prefix(strongPagesPerBook - 1).reduce(0.0) { sum, order in
    let isSameKind = order.rounded(.down) == kind
    let isWordForm = kind == MatchKind.exactWords && order.rounded(.down) == MatchKind.wordForms
    let strength = 1 - (order - order.rounded(.down))
    return sum + (isSameKind ? strength : isWordForm ? strength / 2 : 0)
  } / Double(strongPagesPerBook - 1)
  return kind + Weight.withinKind
    * ((1 - Weight.fewerStrongPages) * (best - kind) + Weight.fewerStrongPages * (1 - furtherStrength))
}

private let invalidCursor = LibraryError(.invalidToolRequest, "Invalid cursor.")

extension Store {
  /// Ranks every matching book by its best page.
  func rankedBooks(_ request: SearchRequest) throws -> RankedBooks {
    let ranking = PageRanking(request, partial: false)
    try ranking.rankPages(in: self)
    var books = try booksWithRunningHeadsLast(try ranking.books(in: self), request, ranking)
    if books.count < enoughFullMatches {
      var found = Set(books.map(\.bestPage.sourceID))
      let pages = try pagesStartingPhrase(request)
      for page in pages where found.insert(page.sourceID).inserted {
        books.append(RankedBook(bestPage: page, matchingPages: pages.count { $0.sourceID == page.sourceID }))
      }
    }
    if books.count < enoughFullMatches {
      let partialRanking = PageRanking(request, partial: true)
      if !partialRanking.isEmpty {
        try partialRanking.rankPages(in: self)
        let found = Set(books.map(\.bestPage.sourceID))
        books += try partialRanking.books(in: self).filter { !found.contains($0.bestPage.sourceID) }
      }
    }
    return RankedBooks(request: request, books: books)
  }

  /// The pages of one book that mention the search, best first, or its best page if only the title or a running head does.
  func rankedPages(ofBook sourceID: String, _ request: SearchRequest) throws -> [RankedPage] {
    var request = request
    request.filters.sourceID = sourceID
    let ranking = PageRanking(request, partial: false)
    try ranking.rankPages(in: self)
    let pages = try ranking.pages(ofBooks: [sourceID], in: self)
    guard pages.isEmpty else {
      let ranked = try pagesWithRunningHeadsLast(pages, request)
      let mentions = ranked.filter(\.isInText)
      return mentions.isEmpty ? Array(ranked.prefix(1)) : mentions
    }
    let startingPhrase = try pagesStartingPhrase(request)
    guard startingPhrase.isEmpty else { return startingPhrase }
    let partialRanking = PageRanking(request, partial: true)
    guard !partialRanking.isEmpty else { return [] }
    try partialRanking.rankPages(in: self)
    return try partialRanking.pages(ofBooks: [sourceID], in: self)
  }

  private func pagesWithRunningHeadsLast(_ pages: [RankedPage], _ request: SearchRequest) throws -> [RankedPage] {
    let mentions = pages.filter(\.isInText)
    var ranked = [RankedPage]()
    let headsByBook = try runningHeads(
      ofBooks: Array(Set(pages.map(\.sourceID))), containingTermsOf: request)
    let checkedPerBook = pagesCheckedPerBook(bookCount: headsByBook.count)
    var checked = [String: Int]()
    for var page in mentions.isEmpty ? pages : mentions {
      if let heads = headsByBook[page.sourceID], checked[page.sourceID, default: 0] < checkedPerBook {
        checked[page.sourceID, default: 0] += 1
        if try matchesOnlyInRunningHeads(page, request, heads) {
          page.order = orderAfterTextMatches(page.order)
          page.isInText = false
        }
      }
      ranked.append(page)
    }
    return inOrder(ranked, by: \.order)
  }

  private func orderAfterTextMatches(_ order: Double) -> Double { MatchKind.onlyInRunningHeads + order / MatchKind.onlyInRunningHeads }

  private func pagesCheckedPerBook(bookCount: Int) -> Int {
    max(minPagesCheckedPerBook, maxPagesCheckedForRunningHeads / max(bookCount, 1))
  }

  private func booksWithRunningHeadsLast(_ books: [RankedBook], _ request: SearchRequest, _ ranking: PageRanking) throws
    -> [RankedBook]
  {
    let headsByBook = try runningHeads(
      ofBooks: books.prefix(maxBooksCheckedForRunningHeads).map(\.bestPage.sourceID), containingTermsOf: request)
    guard !headsByBook.isEmpty else { return books }
    let pagesByBook = Dictionary(
      grouping: try ranking.pages(ofBooks: Array(headsByBook.keys), in: self), by: \.sourceID)
    let checkedPerBook = pagesCheckedPerBook(bookCount: headsByBook.count)
    let adjusted = try books.map { book -> RankedBook in
      guard let heads = headsByBook[book.bestPage.sourceID],
        let pages = pagesByBook[book.bestPage.sourceID]?.filter(\.isInText), !pages.isEmpty
      else { return book }
      let textMatches = try pages.prefix(checkedPerBook).filter { try !matchesOnlyInRunningHeads($0, request, heads) }
      var adjusted = book
      adjusted.matchingPages = textMatches.count
      adjusted.matchingPagesIsMinimum = pages.count > checkedPerBook
      if let best = textMatches.first {
        adjusted.bestPage = best
        adjusted.order = bookOrder(best: best.order, strongest: textMatches.prefix(strongPagesPerBook).map(\.order))
      } else {
        adjusted.bestPage.order = orderAfterTextMatches(book.bestPage.order)
        adjusted.order = adjusted.bestPage.order
      }
      return adjusted
    }
    return inOrder(adjusted, by: \.order)
  }

  private func runningHeads(ofBooks sourceIDs: [String], containingTermsOf request: SearchRequest) throws
    -> [String: RunningHeads]
  {
    let list = String(decoding: try JSONEncoder().encode(sourceIDs), as: UTF8.self)
    let terms = Set(request.wordings.flatMap(\.terms))
    var headsByBook = [String: RunningHeads]()
    for row in try run(
      """
      SELECT source_id, running_heads FROM documents
      WHERE running_heads!='' AND source_id IN (SELECT value FROM json_each(?))
      """, [list])
    {
      let termsInHeads = terms.filter { rangeOfWordForm($0, in: row[1]) != nil }
      if !termsInHeads.isEmpty { headsByBook[row[0]] = RunningHeads(lines: storedHeadingKeys(row[1]), terms: termsInHeads) }
    }
    return headsByBook
  }

  func runningHeadLines(ofBook sourceID: String) throws -> Set<String> {
    storedHeadingKeys(try run("SELECT running_heads FROM documents WHERE source_id=?", [sourceID]).first?.first ?? "")
  }

  func pageText(_ textID: String) throws -> String {
    try run("SELECT body FROM text_search WHERE rowid=CAST(? AS INTEGER)", [textID]).first?.first ?? ""
  }

  private func matchesOnlyInRunningHeads(_ page: RankedPage, _ request: SearchRequest, _ heads: RunningHeads) throws -> Bool {
    let terms = request.wordings[page.wordingIndex].terms.filter(heads.terms.contains)
    guard !terms.isEmpty else { return false }
    let text = try pageText(page.textID)
    return terms.contains { appearsOnlyInRunningHeads($0, text, heads.lines) }
  }

  /// Checks only the lines with the term, because comparing every line of every page is slow.
  private func appearsOnlyInRunningHeads(_ term: String, _ text: String, _ heads: Set<String>) -> Bool {
    if isPlainlyOutsideRunningHeads(term, text, heads) { return false }
    var remaining = text
    var isInHeads = false
    while let found = rangeOfWordForm(term, in: remaining) {
      let line = remaining.lineRange(for: found.lowerBound..<found.lowerBound)
      guard heads.contains(headingKey(String(remaining[line]))) else { return false }
      isInHeads = true
      remaining = String(remaining[line.upperBound...])
    }
    return isInHeads
  }

  /// Returns nil when the file, and every other copy of the page, is unavailable.
  /// Copies in books that are listed themselves are not used, so no book appears twice.
  func hit(for page: RankedPage, _ request: SearchRequest, listedBooks: Set<String> = [], withPassage: Bool = true) throws
    -> Hit?
  {
    let folder = try selectedFolder()
    let locations = try run(
      """
      SELECT d.source_id,d.path,d.title,p.page,d.file_identity,d.warning,d.sha256,d.title_keywords,
          d.author, p.page_label,
          (SELECT count(*) FROM document_pages q WHERE q.source_id=p.source_id AND q.page_label=p.page_label),
          p.recognized, d.publisher, d.published_year, d.first_published_year
      FROM document_pages p JOIN documents d ON d.source_id=p.source_id
      WHERE p.text_id=CAST(?1 AS INTEGER) AND instr(folded_for_matching('/'||d.path),?2)>0
          AND instr(d.attribution,?3)>0 AND (?4='' OR d.source_id=?4)
      ORDER BY d.path, p.page LIMIT 200
      """, [page.textID, request.filters.folder, request.filters.author, request.filters.sourceID]
    ).map(PageLocation.init)
    let own = locations.filter { $0.sourceID == page.sourceID && $0.page == page.page }
    let copies = locations.filter { $0.sourceID != page.sourceID && !listedBooks.contains($0.sourceID) }
    guard
      let cited = (own + copies).first(where: {
        (try? verifiedFile(in: folder, relativePath: $0.path, expectedIdentity: $0.fileIdentity)) != nil
      })
    else { return nil }
    let otherLocations = locations.filter { $0.sourceID != cited.sourceID || $0.page != cited.page }
    var hit = Hit(
      sourceID: cited.sourceID, path: cited.path, title: cited.title, page: cited.page,
      text: withPassage ? String(try passage(for: page, request).prefix(longestPassageCharacters)) : "", fileIdentity: cited.fileIdentity,
      warning: cited.warning)
    hit.publication = cited.publication
    hit.revision = revisionLabel(cited.documentSHA256)
    hit.pageLabel = cited.pageLabel
    hit.pageLabelRepeats = cited.pageLabelRepeats
    hit.isRecognized = cited.isRecognized
    hit.missingWord = page.missingWord
    hit.continuesOnNextPage = page.continuesOnNextPage
    hit.otherLocationCount = otherLocations.count
    hit.otherFilenames = Array(
      Set(otherLocations.map { String($0.path.split(separator: "/").last ?? "") })
    ).sorted().prefix(3).map { $0 }
    if withPassage { hit.citedReferences = try citedReferences(onText: page.textID, request) }
    return hit
  }

  func hit(for book: RankedBook, _ request: SearchRequest, listedBooks: Set<String>, withPassage: Bool = true) throws -> Hit? {
    var hit = try hit(for: book.bestPage, request, listedBooks: listedBooks, withPassage: withPassage)
    hit?.matchingPages = book.matchingPages
    hit?.matchingPagesIsMinimum = book.matchingPagesIsMinimum
    return hit
  }

  private func citedReferences(onText textID: String, _ request: SearchRequest) throws -> [String] {
    var cited = [String]()
    for reference in request.wordings.flatMap(\.references) {
      cited += try run(
        """
        SELECT cited_as FROM subject_citations WHERE text_id=CAST(? AS INTEGER) AND pack=? AND work=?
          AND first_position<=CAST(? AS INTEGER) AND last_position>=CAST(? AS INTEGER)
        ORDER BY last_position-first_position
        """,
        [textID, reference.pack, reference.work, String(reference.lastPosition), String(reference.firstPosition)]
      ).map { $0[0] }
    }
    var seen = Set<String>()
    return Array(cited.filter { seen.insert($0).inserted }.prefix(5))
  }

  private func passage(for page: RankedPage, _ request: SearchRequest) throws -> String {
    let wording = request.wordings[page.wordingIndex]
    guard !page.continuesOnNextPage else { return try passageAcrossPageBreak(page, wording) }
    let body = try pageText(page.textID)
    guard !wording.terms.isEmpty else {
      return excerpt(of: body, around: try citedReferences(onText: page.textID, request).first ?? "")
    }
    let text = textWithoutRunningHeads(body, heads: try runningHeadLines(ofBook: page.sourceID))
    // A page made only of repeated lines still shows its text.
    return excerpt(of: text.contains { !$0.isWhitespace } ? text : body, aroundAnyOf: wording.terms)
  }

  /// The first page of results has passages and further books; later ones continue the book list.
  func search(_ queries: [String], filters: SearchFilters = SearchFilters(), offset: Int = 0) throws -> SearchResult {
    let request = try searchRequest(queries, filters: filters)
    guard request.filters.sourceID.isEmpty else { return try searchInsideBook(request, offset: offset) }
    let ranked = try rankedBooks(request)
    guard offset == 0 || ranked.books.indices.contains(offset) else { throw invalidCursor }
    let listedBooks = Set(ranked.books.map(\.bestPage.sourceID))
    var result = SearchResult(
      matchingBooks: ranked.fullMatchCount, partialMatchBooks: ranked.books.count - ranked.fullMatchCount)
    var next = offset

    func addPassages(before end: Int) throws {
      while next < end && result.hits.count < passagesPerSearch {
        if let hit = try hit(for: ranked.books[next], request, listedBooks: listedBooks) {
          result.hits.append(hit)
        } else {
          result.skippedUnavailable = true
        }
        next += 1
      }
    }
    if offset == 0 {
      try addPassages(before: ranked.fullMatchCount)
      if !result.hits.isEmpty && result.hits.count < passagesPerSearch {
        let shown = Set(result.hits.map(\.id))
        let furtherPages = try PageRanking(request, partial: false)
          .pages(ofBooks: ranked.books.prefix(ranked.fullMatchCount).map(\.bestPage.sourceID), in: self)
        for page in try pagesWithRunningHeadsLast(furtherPages, request) {
          guard result.hits.count < passagesPerSearch else { break }
          if !shown.contains("\(page.sourceID):\(page.page)"),
            let hit = try hit(for: page, request, listedBooks: listedBooks), !shown.contains(hit.id)
          { result.hits.append(hit) }
        }
      }
      try addPassages(before: ranked.books.count)
    }
    // Later pages carry no passages, so they have room for more books; the caller trims to its size limit.
    let listLimit = offset == 0 ? otherBooksPerSearch : otherBooksPerSearch * 4
    while next < ranked.books.count && result.otherBooks.count < listLimit {
      if let hit = try hit(for: ranked.books[next], request, listedBooks: listedBooks, withPassage: false) {
        result.otherBooks.append(hit)
        result.otherBookOffsets.append(next)
      } else {
        result.skippedUnavailable = true
      }
      next += 1
    }
    if next < ranked.books.count { result.nextOffset = next }
    return result
  }

  private func searchInsideBook(_ request: SearchRequest, offset: Int) throws -> SearchResult {
    let pages = try rankedPages(ofBook: request.filters.sourceID, request)
    guard offset == 0 || pages.indices.contains(offset) else { throw invalidCursor }
    var result = SearchResult(matchingBooks: pages.isEmpty ? 0 : 1, matchingPages: pages.filter(\.isInText).count)
    for page in pages.dropFirst(offset).prefix(passagesPerSearch) {
      if let hit = try hit(for: page, request) { result.hits.append(hit) } else { result.skippedUnavailable = true }
    }
    if offset + passagesPerSearch < pages.count { result.nextOffset = offset + passagesPerSearch }
    return result
  }
}
