import Foundation

/// A book and page as ChatGPT cites them, such as "Creation as Sacrament, p. 113 (PDF p. 126)".
struct PageCitation {
  let book: String
  let page: Int
  /// Without "PDF" or "section", the number may be the page's own label instead of its place in the file.
  let isPlaceInFile: Bool

  init?(_ text: String) {
    let whole = NSRange(text.startIndex..., in: text)
    guard
      let (pattern, match) = [placeInFilePattern, anyPagePattern].lazy.compactMap({ pattern in
        pattern.firstMatch(in: text, range: whole).map { (pattern, $0) }
      }).first,
      let number = (1..<match.numberOfRanges).lazy.compactMap({ Range(match.range(at: $0), in: text) }).first,
      let page = Int(text[number]), page > 0
    else { return nil }
    self.page = page
    isPlaceInFile = pattern === placeInFilePattern
    book = [placeInFilePattern, anyPagePattern].reduce(text) { remainder, pattern in
      pattern.stringByReplacingMatches(in: remainder, range: NSRange(remainder.startIndex..., in: remainder), withTemplate: " ")
    }
  }
}

private let furtherPages = #"(?:\s*[-–—,]\s*\d{1,5}(?!\d))*"#
private let placeInFilePattern = try! NSRegularExpression(
  pattern: #"\bPDF\s*(?:pages?|pp?\.?|第)?\s*(\d{1,5})(?!\d)(?:\s*頁)?"# + furtherPages
    + #"|\bsections?\s+(\d{1,5})(?!\d)"# + furtherPages + #"|第\s*(\d{1,5})\s*段"#,
  options: .caseInsensitive)
/// "p" needs a dot or a space, because "p53" is a word in biology.
private let anyPagePattern = try! NSRegularExpression(
  pattern: #"\b(?:pages?\s+|pp?\.\s*|pp?\s+)(\d{1,5})(?!\d)"# + furtherPages + #"|第\s*(\d{1,5})\s*頁"#,
  options: .caseInsensitive)

private let maxCitedPages = 20
/// A shorter title could stand in a citation by chance.
private let minTitleBytesInCitation = 8
private let wordsAboutBooks: Set<String> = ["ed", "eds", "pdf", "epub"]

private func lettersOnly(_ text: String) -> String { foldedForMatching(text).filter { $0.isLetter || $0.isNumber } }

/// Years are left out, because a citation often has one that the title lacks.
private func titleWords(_ text: String) -> [String] {
  foldedForMatching(text).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { word in
    let isYear = word.count == 4 && word.allSatisfy(\.isNumber)
    return !isYear && !isCommonWord(word) && !wordsAboutBooks.contains(word)
  }
}

extension Store {
  /// The pages a citation names, or none when no book fits its words.
  func pages(citedBy citation: PageCitation) throws -> [Hit] {
    let books = try citedBooks(citation.book)
    guard !books.isEmpty else { return [] }
    let locations = try run(
      """
      SELECT p.source_id, p.page FROM json_each(?1) book
      CROSS JOIN document_pages p ON p.source_id=book.value
      WHERE p.page=CAST(?2 AS INTEGER) OR (?3='' AND p.page_label=?2)
      ORDER BY book.key, p.page_label!=?2, p.page LIMIT \(maxCitedPages)
      """,
      [String(decoding: try JSONEncoder().encode(books), as: UTF8.self), String(citation.page), citation.isPlaceInFile ? "1" : ""])
    let hits = locations.compactMap { try? page($0[0], Int($0[1]) ?? 0) }
    guard !hits.isEmpty else { throw LibraryError(.pageUnavailable) }
    return hits
  }

  /// The file with exactly the typed name; otherwise books whose file name, title or author has every typed word;
  /// otherwise those whose whole title was typed, as when a citation also names a chapter;
  /// otherwise those that share the most words, at least half of them.
  private func citedBooks(_ typed: String) throws -> [String] {
    let words = titleWords(typed)
    guard !words.isEmpty else { return [] }
    let books = try run("SELECT source_id, path, title, attribution FROM documents ORDER BY path")
    let citation = lettersOnly(typed)
    let filename = { (book: [String]) in lettersOnly(((book[1] as NSString).lastPathComponent as NSString).deletingPathExtension) }
    let sameName = books.filter { filename($0) == citation }
    guard sameName.isEmpty else { return sameName.map { $0[0] } }
    let withEveryWord = books.filter { book in words.allSatisfy(book[3].contains) }
    guard withEveryWord.isEmpty else { return withEveryWord.map { $0[0] } }
    let wholeTitles = books.filter { book in
      let mainTitle = lettersOnly(String(book[2].prefix { $0 != ":" }))
      return [filename(book), mainTitle].contains { $0.utf8.count >= minTitleBytesInCitation && citation.contains($0) }
    }
    guard wholeTitles.isEmpty else { return wholeTitles.map { $0[0] } }
    // Shorter Latin words stand inside too many others.
    let tellingWords = Set(words.filter { $0.utf8.count >= 3 })
    let shared = books.map { book in tellingWords.count(where: book[3].contains) }
    guard let most = shared.max(), most >= 2, most * 2 >= tellingWords.count else { return [] }
    return zip(books, shared).filter { $0.1 == most }.map { $0.0[0] }
  }
}
