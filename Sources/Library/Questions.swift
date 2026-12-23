import Foundation

/// A question such as "Can you explain erosion?", cut around the subject it asks about.
/// Only a few English forms count, and only when they make up the whole input.
struct SubjectQuestion {
  let introduction: String
  let subject: String
  /// The "is" or "are" that closes "explain what erosion is".
  let ending: String

  init?(_ query: String) {
    let whole = NSRange(query.startIndex..., in: query)
    for form in questionForms {
      guard let match = form.firstMatch(in: query, range: whole) else { continue }
      let parts = (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: query).map { String(query[$0]) } ?? "" }
      // An ending after an unclosed quotation mark may belong to the quotation.
      if parts.count > 2, !parts[1].filter(quotationMarks.contains).count.isMultiple(of: 2) { continue }
      introduction = parts[0]
      subject = parts[1]
      ending = parts.count > 2 ? parts[2] : ""
      return
    }
    return nil
  }

  /// Finds the whole question as a title, or as one that goes on with a subtitle. A title may follow a name and a dash.
  func isTitle(amongPlain titles: [String]) -> Bool {
    let question = plainTitle([introduction, subject, ending].joined(separator: " "))
    let pattern = "(?:^| [-–—] )" + NSRegularExpression.escapedPattern(for: question) + "(?:$| ?[?:(]| [-–—] |_ )"
    guard let asTitle = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return false }
    return titles.contains { asTitle.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
  }
}

/// The form with an ending comes first, because the shorter ones match it too.
private let questionForms = [
  #"((?:can|could)\s+you\s+(?:please\s+)?(?:explain|describe)\s+what)\s+(\S.*?)\s+(is|are)"#,
  #"((?:can|could)\s+you\s+(?:please\s+)?(?:explain|describe))\s+(\S.*?)"#,
  #"(what\s+(?:is|are))\s+(\S.*?)"#,
].map {
  try! NSRegularExpression(
    pattern: #"^\s*"# + $0 + #"\s*\??\s*$"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
}

/// One space between words, and accents written the same way in file names and typed text.
private func plainTitle(_ title: String) -> String {
  title.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
}

extension Store {
  /// File names and stored titles, each on its own, of the books that a search with these filters can return.
  func plainTitles(_ filters: SearchFilters) throws -> [String] {
    var parameters = SQLParameters()
    let conditions = ["EXISTS (SELECT 1 FROM document_pages p WHERE p.source_id=documents.source_id)"]
      + documentConditions(filters, &parameters)
    return try run(
      "SELECT path, title FROM documents WHERE \(conditions.joined(separator: " AND "))", parameters.values
    ).flatMap { row in
      [((row[0] as NSString).lastPathComponent as NSString).deletingPathExtension, row[1]].map(plainTitle)
    }
  }
}
