import Foundation

private let doiPattern = try! NSRegularExpression(
  pattern: #"(?:https?://(?:dx\.)?doi\.org/|doi:\s*)?(?<![\p{L}\p{N}.])(10\.\d{4,9}/[^\s"<>]+)"#,
  options: [.caseInsensitive])
/// On pages an ISBN needs its label, so prices, phone numbers and page ranges never count.
private let labelledISBNPattern = try! NSRegularExpression(
  pattern: #"ISBN(?:-1[03])?:?\s*(\d(?:[-‐\s]?\d){8,11}[-‐\s]?[\dXx])(?![\dXx])"#,
  options: [.caseInsensitive])
/// An unlabelled ISBN in a query has no spaces, so a list of years stays keywords.
private let unlabelledISBNPattern = try! NSRegularExpression(
  pattern: #"(?<![\p{N}-])(\d(?:[-‐]?\d){8,11}[-‐]?[\dXx])(?![\dXx])"#, options: [.caseInsensitive])

/// Trailing sentence punctuation is not part of a DOI; a closing bracket is only when it pairs.
private func trimmedDOI(_ candidate: Substring) -> Substring {
  var doi = candidate
  while let last = doi.last {
    let unpairedBracket = last == ")" && doi.filter { $0 == "(" }.count < doi.filter { $0 == ")" }.count
    guard ".,;:'\"”’»]".contains(last) || unpairedBracket else { break }
    doi = doi.dropLast()
  }
  return doi
}

/// Returns the ISBN-13 for a valid ISBN-10 or ISBN-13, so both spellings of one book match.
func canonicalISBN(_ written: String) -> String? {
  let characters = written.uppercased().filter { $0.isASCII && ($0.isNumber || $0 == "X") }
  let digits = characters.compactMap { $0 == "X" ? 10 : $0.wholeNumberValue }
  func isbn13CheckDigit(_ first12: [Int]) -> Int {
    let weighted = first12.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }
    return (10 - weighted % 10) % 10
  }
  switch digits.count {
  case 10:
    guard !digits.dropLast().contains(10) else { return nil }
    let weighted = digits.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) }
    guard weighted.isMultiple(of: 11) else { return nil }
    let first12 = [9, 7, 8] + digits.prefix(9)
    return (first12 + [isbn13CheckDigit(first12)]).map(String.init).joined()
  case 13:
    guard !digits.contains(10), characters.hasPrefix("978") || characters.hasPrefix("979"),
      isbn13CheckDigit(Array(digits.prefix(12))) == digits[12]
    else { return nil }
    return characters
  default: return nil
  }
}

/// DOIs and ISBNs, matched after normalizing case, hyphens, link prefixes and ISBN-10.
func identifierReferences(in text: String, isQuery: Bool, pack: String) -> [SubjectReference] {
  var found = [SubjectReference]()
  let whole = NSRange(text.startIndex..., in: text)
  for match in doiPattern.matches(in: text, range: whole) {
    guard let start = Range(match.range, in: text)?.lowerBound,
      let doiRange = Range(match.range(at: 1), in: text)
    else { continue }
    let doi = trimmedDOI(text[doiRange])
    found.append(
      SubjectReference(
        pack: pack, work: "doi:" + doi.lowercased(), firstPosition: 0, lastPosition: 0,
        citedAs: String(text[start..<doi.endIndex]), location: start..<doi.endIndex, label: "DOI \(doi)"))
  }
  let isbnPatterns = isQuery ? [labelledISBNPattern, unlabelledISBNPattern] : [labelledISBNPattern]
  for match in isbnPatterns.flatMap({ $0.matches(in: text, range: whole) }) {
    guard let matchRange = Range(match.range, in: text), let numberRange = Range(match.range(at: 1), in: text),
      !found.contains(where: { $0.location.overlaps(matchRange) }),
      let isbn = canonicalISBN(String(text[numberRange]))
    else { continue }
    found.append(
      SubjectReference(
        pack: pack, work: "isbn:" + isbn, firstPosition: 0, lastPosition: 0, citedAs: String(text[matchRange]),
        location: matchRange, label: "ISBN \(isbn)"))
  }
  return found
}

let identifierPack = SubjectPack(
  id: "identifiers", name: "DOI and ISBN", chineseName: "DOI 與 ISBN", 
  switchTitle: "DOI and ISBN search", chineseSwitchTitle: "DOI 與 ISBN 搜尋",
  explanation: "Recognises different ways of writing a DOI or ISBN.",
  chineseExplanation: "辨認 DOI 與 ISBN 的不同寫法。",
  examplesForChatGPT: "10.1000/182, ISBN 978-0-306-40615-7", isAlwaysOn: true, parser: .identifiers)
