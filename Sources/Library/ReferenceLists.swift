import Foundation

// Reference lists and book indexes repeat names more often than the pages that discuss them, so they rank lower.
// Several signs have to agree, because a heading stands only on the first page of a list and pages
// heavy with footnotes also name many works.

private let minimumEntries = 5
/// Annotated bibliographies and biographies have longer entries, which are worth reading.
private let maximumEntryCharacters = 600
private let minimumShareOfPage = 0.6
/// A page that starts with more text than this is a chapter's last page, or has footnotes under its text.
private let maximumShareBeforeEntries = 0.3
private let maximumFootnoteCues = 1

private let minimumIndexLines = 10
private let minimumShareOfLines = 0.5
private let minimumShareWithSeveralPages = 0.25
private let minimumShareInAlphabeticalOrder = 0.8

private func pattern(_ text: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
  try! NSRegularExpression(pattern: text, options: options)
}

/// A line that starts with an inverted name, a repeated-author dash, a bracketed number or a Chinese author and year.
private let entryStart: NSRegularExpression = {
  let particle = #"(?:(?:van|von|der|den|de|del|della|di|da|du|la|le|el|al|ten|ter|bin|ibn)[ -])*"#
  let surname = #"\p{Lu}[\p{L}'’-]+(?: \p{Lu}[\p{L}'’-]+)?"#
  let invertedName = particle + surname + #",\s(?:\p{Lu}\.|\p{Lu}[\p{L}'’-]+)"#
  let nameWithInitials = surname + #" \p{Lu}{1,3}[,.]"#
  let number = #"(?:\d{1,3}\.?\s+)"#
  return pattern(
    "^[ \\t]*(?:\(number)?\(invertedName)|\(number)\(nameWithInitials)|[—–_-]{2,}[.,]?\\s"
      + #"|\[\d{1,3}\]\s*\S|[\p{Han}·、，,]{2,30}[（(]\d{4})"#, .anchorsMatchLines)
}()

private let publicationYear = pattern(#"(?<!\d)(?:1[5-9]|20)\d\d(?!\d)"#)

private let publicationMark = pattern(
  #"\b(?:Press|Publish\w*|Verlag|Books|University|Universit\w+|Journal|Review|Quarterly|Proceedings|Proc|Éditions|Editions)\b"#
    + #"|\b(?:[Ee]ds?|[Tt]rans|[Vv]ols?|pp?)\.|\d ?\(\d+\)|\d[:,] ?\d+[-–]\d+|\bdoi\b|https?://|\p{L}{3,}: \p{Lu}\p{Ll}"#
    + #"|, (?:1[5-9]|20)\d\d\."#
    + #"|出版|書局|书局|書店|书店|學報|学报|期刊"#)

private let footnoteCue = pattern(#"\b(?:ibid|op\. cit|loc\. cit|see also|see|cf|vgl)\b"#, .caseInsensitive)

/// A page number, or a range of them, after a comma and a space, as in "trust, 60-64, 88". Years, decimals and
/// thousands are left out.
private let indexedPage = pattern(
  #"(?<=[\p{L}\p{N}.)’”"])(?:, |[，、] ?)(?:1[0-4]\d\d|\d{1,3})(?:[-–]\d{1,4})?(?:n\.?\d*)?(?![\d.,]*\d|\p{L}|%)"#)

private func matchCount(_ expression: NSRegularExpression, _ text: String) -> Int {
  expression.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
}

/// Tells a page of a reference list or a back-of-book index from a page that says something about its subject.
func isReferenceListOrIndex(_ text: String) -> Bool {
  isReferenceList(text) || isBookIndex(text)
}

/// Short entries, each with a year and a publisher, journal or page range, fill most of the page.
private func isReferenceList(_ text: String) -> Bool {
  let page = text as NSString
  let starts = entryStart.matches(in: text, range: NSRange(location: 0, length: page.length)).map(\.range.location)
  guard starts.count >= minimumEntries, matchCount(footnoteCue, text) <= maximumFootnoteCues,
    Double(starts[0]) <= maximumShareBeforeEntries * Double(page.length)
  else { return false }
  var entries = 0
  var coveredCharacters = 0
  for (start, end) in zip(starts, starts.dropFirst() + [page.length]) where end - start <= maximumEntryCharacters {
    let entry = page.substring(with: NSRange(location: start, length: end - start))
    guard matchCount(publicationYear, entry) > 0, matchCount(publicationMark, entry) > 0 else { continue }
    entries += 1
    coveredCharacters += end - start
  }
  return entries >= minimumEntries && Double(coveredCharacters) >= minimumShareOfPage * Double(page.length)
}

/// Most lines name page numbers, and either several at once or in alphabetical order.
private func isBookIndex(_ text: String) -> Bool {
  let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains(where: \.isLetter) }
  guard lines.count >= minimumIndexLines else { return false }
  let entries = lines.map { (line: $0, pages: matchCount(indexedPage, $0)) }.filter { $0.pages > 0 }
  guard entries.count >= minimumIndexLines, Double(entries.count) >= minimumShareOfLines * Double(lines.count)
  else { return false }
  if Double(entries.count(where: { $0.pages > 1 })) >= minimumShareWithSeveralPages * Double(entries.count) { return true }
  let initials = entries.compactMap { $0.line.first(where: \.isLetter)?.lowercased() }
  let inOrder = zip(initials, initials.dropFirst()).count { $0 <= $1 }
  return Double(inOrder) >= minimumShareInAlphabeticalOrder * Double(initials.count - 1)
}
