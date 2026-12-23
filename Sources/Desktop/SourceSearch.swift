import SwiftUI

/// A long list cut into numbered steps. "Page" is kept for the pages of a book.
struct ListSteps {
  static let itemsPerStep = 20
  private static let mostShortcuts = 7

  var itemCount = 0
  var current = 1

  var count: Int { (itemCount + Self.itemsPerStep - 1) / Self.itemsPerStep }
  var itemsBefore: Int { (current - 1) * Self.itemsPerStep }
  var shownItems: ClosedRange<Int> { itemsBefore + 1...max(itemsBefore + 1, min(current * Self.itemsPerStep, itemCount)) }

  /// Step numbers to offer, with nil for a gap. Long lists always give seven, so the buttons stay in place.
  var shortcuts: [Int?] {
    guard count > Self.mostShortcuts else { return (0..<count).map { $0 + 1 } }
    if current <= 4 { return [1, 2, 3, 4, 5, nil, count] }
    if current >= count - 3 { return [1, nil] + (count - 4...count).map { $0 } }
    return [1, nil, current - 1, current, current + 1, nil, count]
  }
}

enum BookOrder: Hashable { case bestMatch, mostPages }

/// What Check a Source shows: books that match, then the pages of the opened one.
/// A book and page, or a source code from an earlier chat, fills `pages` alone.
struct SourceSearch {
  var hasSearched = false
  var isSearching = false
  /// Sorting, opening a book or moving through a list, which keep the search itself.
  var isChangingList = false
  var searchedWords: [String] = []
  var searchedPhrases: [[String]] = []
  var skippedWords: [String] = []
  var books: [Hit] = []
  var matchingBooks = 0
  var partialMatchBooks = 0
  var bookOrder = BookOrder.bestMatch
  var openedBook: Hit?
  var pages: [Hit] = []
  var matchingPages = 0
  var skippedUnavailable = false

  fileprivate var rankedBooks: RankedBooks?
  fileprivate var rankedPages: [RankedPage] = []
  var bookStep = 1
  var pageStep = 1

  /// A citation can fit pages of several books.
  var pagesByBook: [[Hit]] {
    pages.reduce(into: []) { books, page in
      if books.last?.first?.sourceID == page.sourceID { books[books.count - 1].append(page) } else { books.append([page]) }
    }
  }
  var foundOnlyInTitle: Bool { openedBook != nil && matchingPages == 0 }
  /// One step of a longer list can be empty when its files are unavailable; the others may not be.
  var foundNothing: Bool { hasSearched && openedBook == nil && books.isEmpty && pages.isEmpty && bookSteps.count <= 1 }
  var bookSteps: ListSteps { ListSteps(itemCount: matchingBooks + partialMatchBooks, current: bookStep) }
  var pageSteps: ListSteps { ListSteps(itemCount: matchingPages, current: pageStep) }
  /// With a single matching book there is no list to go back to.
  var canReturnToBooks: Bool { openedBook != nil && matchingBooks + partialMatchBooks > 1 }

  fileprivate mutating func showBooks(step: Int) throws {
    guard let rankedBooks else { return }
    let store = try Store()
    let listedBooks = Set(rankedBooks.books.map(\.bestPage.sourceID))
    bookStep = step
    let shown = inChosenOrder(rankedBooks.books).dropFirst(bookSteps.itemsBefore).prefix(ListSteps.itemsPerStep)
    books = try shown.compactMap { try store.hit(for: $0, rankedBooks.request, listedBooks: listedBooks) }
    if books.count < shown.count { skippedUnavailable = true }
  }

  private func inChosenOrder(_ books: [RankedBook]) -> [RankedBook] {
    guard bookOrder == .mostPages else { return books }
    return books.enumerated().sorted { first, second in
      if first.element.isPartialMatch != second.element.isPartialMatch { return second.element.isPartialMatch }
      return (-first.element.matchingPages, first.offset) < (-second.element.matchingPages, second.offset)
    }.map(\.element)
  }

  fileprivate mutating func showPages(step: Int) throws {
    guard let rankedBooks else { return }
    let store = try Store()
    pageStep = step
    let shown = rankedPages.dropFirst(pageSteps.itemsBefore).prefix(ListSteps.itemsPerStep)
    pages = try shown.compactMap { try store.hit(for: $0, rankedBooks.request) }
    if pages.count < shown.count { skippedUnavailable = true }
  }

  fileprivate mutating func openBook(_ book: Hit) throws {
    guard let rankedBooks else { return }
    openedBook = book
    // A book is read from front to back; its best page is already shown in the list.
    rankedPages = try Store().rankedPages(ofBook: book.sourceID, rankedBooks.request)
      .filter(\.isInText).sorted { $0.page < $1.page }
    matchingPages = rankedPages.count
    try showPages(step: 1)
  }

  fileprivate mutating func closeBook() {
    openedBook = nil
    pages = []
    rankedPages = []
  }

  fileprivate static func found(_ query: String, page: Int) throws -> SourceSearch {
    var search = SourceSearch()
    let store = try Store()
    if query.count == 16 && query.allSatisfy(\.isHexDigit) {
      search.pages = [try store.page(query, page)]
    } else if let citation = PageCitation(query), case let cited = try store.pages(citedBy: citation), !cited.isEmpty {
      search.pages = cited
    } else {
      let request = try store.searchRequest([query])
      search.searchedWords = request.wordings.flatMap(\.keywords)
      search.searchedPhrases = request.wordings.flatMap(\.phrases)
      search.skippedWords = request.wordings.flatMap(\.skippedWords)
      let ranked = try store.rankedBooks(request)
      search.rankedBooks = ranked
      search.matchingBooks = ranked.fullMatchCount
      search.partialMatchBooks = ranked.books.count - ranked.fullMatchCount
      try search.showBooks(step: 1)
      if ranked.books.count == 1, let onlyBook = search.books.first { try search.openBook(onlyBook) }
    }
    search.hasSearched = true
    return search
  }
}

extension LibraryModel {
  func find(_ query: String, page: Int) {
    sourceSearch.isSearching = true
    updateSourceSearch(onFailure: SourceSearch()) { try .found(query, page: page) }
  }

  func showBooks(step: Int) { changeSourceSearch { try $0.showBooks(step: step) } }

  func sortBooks(by order: BookOrder) {
    changeSourceSearch { search in
      search.bookOrder = order
      try search.showBooks(step: 1)
    }
  }

  func openBook(_ book: Hit) { changeSourceSearch { try $0.openBook(book) } }

  func closeBook() {
    latestRequest = UUID()
    sourceSearch.isSearching = false
    sourceSearch.isChangingList = false
    sourceSearch.closeBook()
  }

  func showPages(step: Int) { changeSourceSearch { try $0.showPages(step: step) } }

  private func changeSourceSearch(_ change: @escaping (inout SourceSearch) throws -> Void) {
    // Results on screen belong to an earlier search while a new one runs.
    guard !sourceSearch.isSearching && !sourceSearch.isChangingList else { return }
    let unchanged = sourceSearch
    sourceSearch.isChangingList = true
    updateSourceSearch(onFailure: unchanged) {
      var changed = unchanged
      try change(&changed)
      return changed
    }
  }

  private func updateSourceSearch(
    onFailure fallback: SourceSearch, _ update: @escaping () throws -> SourceSearch
  ) {
    let request = UUID()
    latestRequest = request
    problem = nil
    // Earlier results stay on screen until the new ones are ready.
    Task {
      do {
        let updated = try await Task.detached { try update() }.value
        if latestRequest == request { sourceSearch = updated }
      } catch {
        if latestRequest == request {
          sourceSearch = fallback
          report(error)
        }
      }
    }
  }
}

/// Bold for each searched word and its longer forms, or for a word that starts alike when none is there.
/// A quoted phrase is bold as a whole, or word by word when the passage does not show all of it.
/// Common words are bold only beside another bold word, so a quotation reads as one.
func highlighted(
  _ passage: String, words: [String], phrases: [[String]] = [], commonWords: [String] = []
) -> AttributedString {
  let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  func ranges(of pattern: String, isRegularExpression: Bool) -> [Range<String.Index>] {
    var found = [Range<String.Index>]()
    var start = passage.startIndex
    while let range = passage.range(
      of: pattern, options: isRegularExpression ? [.regularExpression, .caseInsensitive] : options,
      range: start..<passage.endIndex), !range.isEmpty
    {
      found.append(range)
      start = range.upperBound
    }
    return found
  }
  func wordBoundary(at character: Character?) -> String { character?.isASCII == true ? "\\b" : "" }
  var matches = [Range<String.Index>]()
  var words = words
  var commonWords = commonWords
  for phrase in phrases {
    let wholePhrase = ranges(
      of: wordBoundary(at: phrase.first?.first)
        + phrase.map(NSRegularExpression.escapedPattern).joined(separator: "[^\\p{L}\\p{N}]+")
        + wordBoundary(at: phrase.last?.last), isRegularExpression: true)
    matches += wholePhrase
    if wholePhrase.isEmpty {
      words += phrase.filter { !isCommonWord($0) }
      commonWords += phrase.filter(isCommonWord)
    }
  }
  for word in words where !word.isEmpty {
    guard word.unicodeScalars.allSatisfy(\.isASCII) else {
      matches += ranges(of: word, isRegularExpression: false)
      continue
    }
    let whole = ranges(of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\w*", isRegularExpression: true)
    let start = NSRegularExpression.escapedPattern(for: String(word.prefix(max(4, (word.count + 1) / 2))))
    matches += whole.isEmpty && word.count > 4 ? ranges(of: "\\b" + start + "\\w*", isRegularExpression: true) : whole
  }
  func areNeighbours(_ first: Range<String.Index>, _ second: Range<String.Index>) -> Bool {
    first.upperBound <= second.lowerBound
      && passage[first.upperBound..<second.lowerBound].allSatisfy { $0.isWhitespace || $0 == "," }
  }
  let common = Set(commonWords.map { $0.lowercased() }).flatMap {
    ranges(of: "\\b" + NSRegularExpression.escapedPattern(for: $0) + "\\b", isRegularExpression: true)
  }.sorted { $0.lowerBound < $1.lowerBound }
  for word in common where matches.contains(where: { areNeighbours($0, word) }) { matches.append(word) }
  for word in common.reversed() where matches.contains(where: { areNeighbours(word, $0) }) { matches.append(word) }
  var result = AttributedString()
  var position = passage.startIndex
  let longestFirst = matches.sorted { ($0.lowerBound, $1.upperBound) < ($1.lowerBound, $0.upperBound) }
  for match in longestFirst where match.lowerBound >= position {
    result += AttributedString(String(passage[position..<match.lowerBound]))
    var bold = AttributedString(String(passage[match]))
    bold.inlinePresentationIntent = .stronglyEmphasized
    bold.foregroundColor = .primary
    result += bold
    position = match.upperBound
  }
  return result + AttributedString(String(passage[position...]))
}
