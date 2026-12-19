import Foundation

/// A work cited by chapter and verse, with the abbreviations citations use for it.
struct CitedWork {
  let name: String
  let latinAliases: [String]
  let chineseAliases: [String]
}

/// Prefixes a numbered book's names: 1 Sam, 1Sam, I Sam, First Sam.
func numbered(_ ordinal: Int, _ bases: [String]) -> [String] {
  let prefixes = [
    1: ["1 ", "1", "I ", "First "], 2: ["2 ", "2", "II ", "Second "], 3: ["3 ", "3", "III ", "Third "],
  ][ordinal]!
  return prefixes.flatMap { prefix in bases.map { prefix + $0 } }
}

private struct AliasRule {
  let workIndex: Int
  let chapterOnlyAllowed: Bool
}

private func alternation(_ aliases: [String]) -> String {
  aliases.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }
    .joined(separator: "|")
}

private let latinVerseTail =
  #"\.?\s*(\d{1,3})(?:(?:\s*[:.]\s*|,)(\d{1,3}))?(?:\s*[-–—]\s*(\d{1,3})(?:(?:\s*[:.]\s*|,)(\d{1,3}))?)?(?!\d)"#
/// A period is not a separator here: Chinese prose writes decimals such as 多3.5倍.
private let chineseVerseTail =
  #"\s*(\d{1,3})(?:\s*[:：]\s*(\d{1,3}))?(?:\s*[-–—~至]\s*(\d{1,3})(?:\s*[:：]\s*(\d{1,3}))?)?(?!\d)"#
private let chineseChapterTail =
  #"\s*(\d{1,3})\s*章(?:\s*(\d{1,3})\s*(?:[-–—~至]\s*(\d{1,3})\s*)?節)?"#
/// Older books write the chapter in Roman numerals, as in Ps. xxiii. 1. On a page the numeral must be
/// followed by a dot or comma and a verse, so prose such as "Am I 30" never counts.
private let romanPageTail = #"(?:\.\s*|\s+)([ivxlcIVXLC]{1,8})[.,]\s*(\d{1,3})(?:\s*[-–—]\s*(\d{1,3}))?(?!\d)"#
private let romanQueryTail = #"(?:\.\s*|\s+)([ivxlc]{1,8})(?:[.,]\s*|\s+)(\d{1,3})(?:\s*[-–—]\s*(\d{1,3}))?(?!\d)"#

/// Accepts only canonical numerals up to 150, the longest book's chapter count.
private func romanNumeralValue(_ written: Substring) -> Int? {
  let numerals: [(value: Int, symbol: String)] = [
    (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
  ]
  let lowercased = written.lowercased()
  guard lowercased == written || written.uppercased() == written else { return nil }
  var remainder = Substring(lowercased)
  var value = 0
  for numeral in numerals {
    while remainder.hasPrefix(numeral.symbol) {
      value += numeral.value
      remainder = remainder.dropFirst(numeral.symbol.count)
    }
  }
  var canonical = ""
  var rest = value
  for numeral in numerals {
    while rest >= numeral.value {
      canonical += numeral.symbol
      rest -= numeral.value
    }
  }
  return remainder.isEmpty && canonical == lowercased && (1...150).contains(value) ? value : nil
}

private let continuation = try! NSRegularExpression(
  pattern: #"^\s*;\s*(\d{1,3})\s*[:：.]\s*(\d{1,3})(?:\s*[-–—]\s*(\d{1,3}))?(?!\d)"#)

/// Positions are chapter * 1000 + verse. A whole chapter spans verse 0 to 999.
private let versesPerChapterLimit = 1000

private func verseRange(
  chapter: Int, verse: Int?, endFirst: Int?, endVerse: Int?
) -> (first: Int, last: Int)? {
  let limit = versesPerChapterLimit
  switch (verse, endFirst, endVerse) {
  case (nil, nil, _): return (chapter * limit, chapter * limit + limit - 1)
  case (nil, let endChapter?, _):
    return endChapter >= chapter ? (chapter * limit, endChapter * limit + limit - 1) : nil
  case (let verse?, nil, _): return (chapter * limit + verse, chapter * limit + verse)
  case (let verse?, let endChapter?, let endVerse?):
    return endChapter >= chapter ? (chapter * limit + verse, endChapter * limit + endVerse) : nil
  case (let verse?, let lastVerse?, nil):
    return lastVerse >= verse ? (chapter * limit + verse, chapter * limit + lastVerse) : nil
  }
}

private func rangeLabel(work: String, first: Int, last: Int) -> String {
  let (startChapter, startVerse) = first.quotientAndRemainder(dividingBy: versesPerChapterLimit)
  let (endChapter, endVerse) = last.quotientAndRemainder(dividingBy: versesPerChapterLimit)
  if startVerse == 0 && endVerse == versesPerChapterLimit - 1 {
    return startChapter == endChapter ? "\(work) \(startChapter)" : "\(work) \(startChapter)-\(endChapter)"
  }
  if startChapter == endChapter {
    return startVerse == endVerse
      ? "\(work) \(startChapter):\(startVerse)" : "\(work) \(startChapter):\(startVerse)-\(endVerse)"
  }
  return "\(work) \(startChapter):\(startVerse)-\(endChapter):\(endVerse)"
}

private func number(_ match: NSTextCheckingResult, _ group: Int, in text: String) -> Int? {
  Range(match.range(at: group), in: text).flatMap { Int(text[$0]) }
}

/// Finds citations such as Isa 40:29-31, Is. 40.29, Isaiah 40, 以賽亞書40:29 and 賽40章29節 for one list of works.
struct ChapterAndVerseParser {
  private let works: [CitedWork]
  private let aliasRules: [String: AliasRule]
  private let pagePatterns: [NSRegularExpression]
  private let queryPatterns: [NSRegularExpression]

  /// Names that are also everyday words or personal names need a verse to count as a citation on a page.
  init(works: [CitedWork], namesNeedingVerse: Set<String>) {
    self.works = works
    var rules = [String: AliasRule]()
    for (index, work) in works.enumerated() {
      for alias in work.latinAliases {
        let lastWord = alias.split(separator: " ").last.map(String.init) ?? ""
        let distinctive = alias.count >= 5 && !namesNeedingVerse.contains(alias)
          && !namesNeedingVerse.contains(lastWord)
        rules[alias.lowercased()] = AliasRule(workIndex: index, chapterOnlyAllowed: distinctive)
      }
      for alias in work.chineseAliases {
        rules[alias] = AliasRule(workIndex: index, chapterOnlyAllowed: alias.count >= 3)
      }
    }
    aliasRules = rules
    /// Order matters: the last two patterns give a chapter and verses within that chapter only.
    func patterns(caseInsensitive: Bool) -> [NSRegularExpression] {
      let latin = alternation(works.flatMap(\.latinAliases))
      let chinese = alternation(works.flatMap(\.chineseAliases))
      let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
      return [
        try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])("# + latin + ")" + latinVerseTail, options: options),
        try! NSRegularExpression(pattern: "(" + chinese + ")" + chineseVerseTail),
        try! NSRegularExpression(pattern: "(" + chinese + ")" + chineseChapterTail),
        try! NSRegularExpression(
          pattern: #"(?<![\p{L}\p{N}])("# + latin + ")" + (caseInsensitive ? romanQueryTail : romanPageTail),
          options: options),
      ]
    }
    pagePatterns = patterns(caseInsensitive: false)
    queryPatterns = patterns(caseInsensitive: true)
  }

  func references(in text: String, isQuery: Bool, pack: String) -> [SubjectReference] {
    var found = [SubjectReference]()
    func add(work: String, range: (first: Int, last: Int), citedAs: String, location: Range<String.Index>) {
      found.append(
        SubjectReference(
          pack: pack, work: work, firstPosition: range.first, lastPosition: range.last, citedAs: citedAs,
          location: location, label: rangeLabel(work: work, first: range.first, last: range.last)))
    }
    let whole = NSRange(text.startIndex..., in: text)
    for (patternIndex, pattern) in (isQuery ? queryPatterns : pagePatterns).enumerated() {
      let hasSingleChapter = patternIndex >= 2
      let hasRomanChapter = patternIndex == 3
      for match in pattern.matches(in: text, range: whole) {
        guard let aliasRange = Range(match.range(at: 1), in: text),
          let matchRange = Range(match.range, in: text),
          let rule = aliasRules[String(text[aliasRange]).lowercased()] ?? aliasRules[String(text[aliasRange])],
          let chapterRange = Range(match.range(at: 2), in: text),
          let chapter = hasRomanChapter ? romanNumeralValue(text[chapterRange]) : Int(text[chapterRange]),
          chapter > 0
        else { continue }
        let verse = number(match, 3, in: text)
        let range =
          hasSingleChapter
          ? verseRange(chapter: chapter, verse: verse, endFirst: number(match, 4, in: text), endVerse: nil)
          : verseRange(
            chapter: chapter, verse: verse, endFirst: number(match, 4, in: text),
            endVerse: number(match, 5, in: text))
        let chapterOnlyAllowed = rule.chapterOnlyAllowed || (isQuery && text[aliasRange].count >= 3)
        guard let range, verse != nil || chapterOnlyAllowed else { continue }
        let work = works[rule.workIndex].name
        add(work: work, range: range, citedAs: String(text[matchRange]), location: matchRange)
        var tailStart = matchRange.upperBound
        while let next = continuation.firstMatch(in: text, range: NSRange(tailStart..<text.endIndex, in: text)),
          let nextRange = Range(next.range, in: text),
          let nextChapter = number(next, 1, in: text), let nextVerse = number(next, 2, in: text)
        {
          let lastVerse = number(next, 3, in: text) ?? nextVerse
          if lastVerse >= nextVerse {
            let limit = versesPerChapterLimit
            add(
              work: work, range: (nextChapter * limit + nextVerse, nextChapter * limit + lastVerse),
              citedAs: String(text[nextRange]).trimmingCharacters(in: CharacterSet(charactersIn: "; ")),
              location: nextRange)
          }
          tailStart = nextRange.upperBound
        }
      }
    }
    return found
  }
}
