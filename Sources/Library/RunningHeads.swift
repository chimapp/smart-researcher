import Foundation

// A running head is a line such as a book, chapter or course title printed on many pages.
// A page that matches a search only there ranks last, and its excerpt leaves the line out.

private let edgeLinesPerPage = 2
/// A slide title carried over several slides is content, so an edge line must be on many pages.
private let minimumEdgeRepeats = 5
private let minimumEdgeShareOfPages = 0.25
private let minimumPagesForAnywhereRule = 4

/// Numbers are ignored, so "Chapter 3 · 41" and "Chapter 3 · 42" are one heading.
func headingKey(_ line: String) -> String {
  var key = String.UnicodeScalarView()
  var isAfterSpace = false
  var isAfterDigit = false
  for scalar in line.lowercased().unicodeScalars {
    if scalar.properties.isWhitespace {
      isAfterSpace = !key.isEmpty
      continue
    }
    if isAfterSpace { key.append(" ") }
    let isDigit = ("0"..."9").contains(scalar)
    if !isDigit { key.append(scalar) } else if isAfterSpace || !isAfterDigit { key.append("#") }
    isAfterDigit = isDigit
    isAfterSpace = false
  }
  return String(key)
}

/// Heading keys of lines at the top or bottom of many pages, or anywhere on at least half of them.
func runningHeads(inPages pages: [String]) -> Set<String> {
  var edgeRepeats = [String: Int]()
  var pageRepeats = [String: Int]()
  for page in pages {
    let keys = page.split(whereSeparator: \.isNewline).map { headingKey(String($0)) }
      .filter { $0.contains(where: \.isLetter) }
    for key in Set(keys.prefix(edgeLinesPerPage) + keys.suffix(edgeLinesPerPage)) { edgeRepeats[key, default: 0] += 1 }
    for key in Set(keys) { pageRepeats[key, default: 0] += 1 }
  }
  let onEdges = edgeRepeats.filter {
    $0.value >= minimumEdgeRepeats && Double($0.value) >= minimumEdgeShareOfPages * Double(pages.count)
  }.keys
  let onHalfThePages: [String] = pages.count < minimumPagesForAnywhereRule
    ? [] : Array(pageRepeats.filter { $0.value * 2 >= pages.count }.keys)
  return Set(onEdges).union(onHalfThePages)
}

/// Reads the heading keys stored with a document.
func storedHeadingKeys(_ stored: String) -> Set<String> { Set(stored.split(separator: "\n").map(String.init)) }

func textWithoutRunningHeads(_ text: String, heads: Set<String>) -> String {
  text.split(whereSeparator: \.isNewline).filter { !heads.contains(headingKey(String($0))) }
    .joined(separator: "\n")
}

/// The end of a page and the start of the next as one text, without the running heads and page numbers between them.
/// Nil when either page holds nothing else.
func textAcrossPageBreak(_ page: String, _ nextPage: String, heads: Set<String>, reach: Int) -> String? {
  func isBetweenPages(_ line: Substring) -> Bool {
    !line.contains(where: \.isLetter) || heads.contains(headingKey(String(line)))
  }
  let lines = page.split(whereSeparator: \.isNewline), nextLines = nextPage.split(whereSeparator: \.isNewline)
  guard let lastLine = lines.lastIndex(where: { !isBetweenPages($0) }),
    let firstLine = nextLines.firstIndex(where: { !isBetweenPages($0) })
  else { return nil }
  return lines[...lastLine].joined(separator: "\n").suffix(reach) + "\n"
    + nextLines[firstLine...].joined(separator: "\n").prefix(reach)
}
