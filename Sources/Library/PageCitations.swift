import Foundation

/// A book and page as ChatGPT cites them, such as "Creation as Sacrament, p. 113 (PDF p. 126)", or as people type them.
struct PageCitation {
  let book: String
  /// A number, or a Roman numeral that can only be a page's own label.
  let page: String
  /// Without "PDF" or "section", the number may be the page's own label instead of its place in the file.
  let isPlaceInFile: Bool
  /// "p53" may be a page or a word, such as the name of a gene.
  let mayBeWord: Bool

  init?(_ text: String) {
    let whole = NSRange(text.startIndex..., in: text)
    for form in PageForm.allCases {
      guard let match = form.pattern.firstMatch(in: text, range: whole),
        let written = (1..<match.numberOfRanges).lazy.compactMap({ Range(match.range(at: $0), in: text) }).first,
        let page = pageNumber(text[written])
      else { continue }
      self.page = page
      isPlaceInFile = form == .placeInFile
      mayBeWord = form == .joined
      book = PageForm.allCases.reduce(text) { remainder, form in
        form.pattern.stringByReplacingMatches(
          in: remainder, range: NSRange(remainder.startIndex..., in: remainder), withTemplate: " ")
      }
      return
    }
    return nil
  }
}

/// In the order they are tried: a citation with both a printed and a PDF page opens the PDF page.
private enum PageForm: CaseIterable {
  case placeInFile, anyPage, romanNumeral, joined
  var pattern: NSRegularExpression { pagePatterns[self]! }
}

private let pagePatterns: [PageForm: NSRegularExpression] = {
  let number = #"(\d{1,5})(?!\d)"#
  let range = #"(?:\s*(?:[-–—~～至到]|to\b)\s*\d{1,5}(?!\d))*"#
  let furtherPages = #"(?:\s*(?:[-–—~～至到,，、&]|to\b|and\b)\s*\d{1,5}(?!\d))*(?:\s*ff?\b\.?)?"#
  // A Chinese title may stand right before the word, so only Latin letters and digits make it part of another word.
  let wordStart = #"(?<![\p{Latin}\d])"#
  let separator = #"(?:[\s.:：#＃]|no\.?|numbers?)"#
  let latinPage = "(?:(?:pages?|pgs?|pp)\(separator)*|p\(separator)+)"
  let chinesePage = #"[頁页]\s*[碼码數数]?\s*[:：]?\s*"#
  let forms: [PageForm: [String]] = [
    .placeInFile: [
      wordStart + "PDF\(separator)*(?:\(latinPage)|p|第\\s*|\(chinesePage))?" + number + furtherPages + #"(?:\s*[頁页])?"#,
      wordStart + "(?:sections?|sec|§)\(separator)*" + number + furtherPages,
      #"第\s*"# + number + range + #"\s*段"#,
    ],
    .anyPage: [
      wordStart + latinPage + number + furtherPages,
      #"第\s*"# + number + furtherPages + #"\s*[頁页]"#,
      #"第\s*([〇零一二三四五六七八九十百千]+)\s*[頁页]"#,
      #"(?<!\d)"# + number + range + #"\s*[頁页]"#,
      chinesePage + number + furtherPages,
    ],
    .romanNumeral: [
      wordStart + #"(?:pages?|pgs?|pp?)[\s.]+([ivxl]{1,8})(?:\s*[-–—]\s*[ivxl]{1,8})?(?![\p{Latin}\d])"#,
      #"第\s*([ivxl]{1,8})\s*[頁页]"#,
    ],
    .joined: [wordStart + "p" + number + #"(?!\p{Latin})"#],
  ]
  return forms.mapValues { try! NSRegularExpression(pattern: $0.joined(separator: "|"), options: .caseInsensitive) }
}()

/// Also reads full-width digits and Chinese numerals.
private func pageNumber(_ written: Substring) -> String? {
  let digits = written.compactMap(\.wholeNumberValue)
  if digits.isEmpty { return written.lowercased() }
  let isChinese = written.contains { "十百千".contains($0) }
  let number = isChinese ? chineseNumberValue(digits) : digits.reduce(0) { $0 * 10 + $1 }
  return number > 0 ? String(number) : nil
}

/// Such as 一百二十六: a digit counts the unit after it, and a unit alone counts once.
private func chineseNumberValue(_ values: [Int]) -> Int {
  var total = 0, digit = 0
  for value in values {
    if value >= 10 {
      total += max(digit, 1) * value
      digit = 0
    } else {
      digit = value
    }
  }
  return total + digit
}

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
    let books = try citedBooks(citation.book, onlyByWholeTitle: citation.mayBeWord)
    guard !books.isEmpty else { return [] }
    let locations = try run(
      """
      SELECT p.source_id, p.page FROM json_each(?1) book
      CROSS JOIN document_pages p ON p.source_id=book.value
      WHERE p.page=CAST(?2 AS INTEGER) OR (?3='' AND p.page_label=?2 COLLATE NOCASE)
      ORDER BY book.key, p.page_label!=?2 COLLATE NOCASE, p.page LIMIT \(maxCitedPages)
      """,
      [String(decoding: try JSONEncoder().encode(books), as: UTF8.self), citation.page, citation.isPlaceInFile ? "1" : ""])
    let hits = locations.compactMap { try? page($0[0], Int($0[1]) ?? 0) }
    guard !hits.isEmpty || citation.mayBeWord else { throw LibraryError(.pageUnavailable) }
    return hits
  }

  /// The file with exactly the typed name; otherwise books whose file name, title or author has every typed word;
  /// otherwise those whose whole title was typed, as when a citation also names a chapter;
  /// otherwise those that share the most words, at least half of them.
  private func citedBooks(_ typed: String, onlyByWholeTitle: Bool) throws -> [String] {
    let words = titleWords(typed)
    guard !words.isEmpty else { return [] }
    let books = try run("SELECT source_id, path, title, attribution FROM documents ORDER BY path")
    let citation = lettersOnly(typed)
    let filename = { (book: [String]) in lettersOnly(((book[1] as NSString).lastPathComponent as NSString).deletingPathExtension) }
    if !onlyByWholeTitle {
      let sameName = books.filter { filename($0) == citation }
      guard sameName.isEmpty else { return sameName.map { $0[0] } }
      let withEveryWord = books.filter { book in words.allSatisfy(book[3].contains) }
      guard withEveryWord.isEmpty else { return withEveryWord.map { $0[0] } }
    }
    let wholeTitles = books.filter { book in
      let mainTitle = lettersOnly(String(book[2].prefix { $0 != ":" }))
      // Files are often named "Author - Title".
      let nameParts = onlyByWholeTitle ? ((book[1] as NSString).lastPathComponent as NSString).deletingPathExtension.components(separatedBy: " - ").map(lettersOnly) : []
      return ([filename(book), mainTitle] + nameParts).contains { $0.utf8.count >= minTitleBytesInCitation && citation.contains($0) }
    }
    guard wholeTitles.isEmpty && !onlyByWholeTitle else { return wholeTitles.map { $0[0] } }
    // Shorter Latin words stand inside too many others.
    let tellingWords = Set(words.filter { $0.utf8.count >= 3 })
    let shared = books.map { book in tellingWords.count(where: book[3].contains) }
    guard let most = shared.max(), most >= 2, most * 2 >= tellingWords.count else { return [] }
    return zip(books, shared).filter { $0.1 == most }.map { $0.0[0] }
  }
}
