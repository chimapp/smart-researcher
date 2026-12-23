import SwiftUI

private let resultsPerStep = 20

enum BookOrder: Hashable { case bestMatch, mostPages }

/// What Check a Source shows: books that match, then the pages of the opened one.
/// A source code from ChatGPT fills `pages` alone.
struct SourceSearch {
  var hasSearched = false
  var isSearching = false
  var searchedWords: [String] = []
  var books: [Hit] = []
  var matchingBooks = 0
  var partialMatchBooks = 0
  var bookOrder = BookOrder.bestMatch
  var hasMoreBooks = false
  var openedBook: Hit?
  var pages: [Hit] = []
  var matchingPages = 0
  var hasMorePages = false
  var skippedUnavailable = false

  fileprivate var rankedBooks: RankedBooks?
  fileprivate var rankedPages: [RankedPage] = []
  fileprivate var nextBook = 0
  fileprivate var nextPage = 0

  var foundOnlyInTitle: Bool { openedBook != nil && matchingPages == 0 }
  var foundNothing: Bool { hasSearched && openedBook == nil && books.isEmpty && pages.isEmpty }
  /// With a single matching book there is no list to go back to.
  var canReturnToBooks: Bool { openedBook != nil && matchingBooks + partialMatchBooks > 1 }

  fileprivate mutating func showMoreBooks() throws {
    guard let rankedBooks else { return }
    let store = try Store()
    let listedBooks = Set(rankedBooks.books.map(\.bestPage.sourceID))
    let ordered = inChosenOrder(rankedBooks.books)
    let end = books.count + resultsPerStep
    while nextBook < ordered.count && books.count < end {
      if let hit = try store.hit(for: ordered[nextBook], rankedBooks.request, listedBooks: listedBooks) {
        books.append(hit)
      } else {
        skippedUnavailable = true
      }
      nextBook += 1
    }
    hasMoreBooks = nextBook < ordered.count
  }

  private func inChosenOrder(_ books: [RankedBook]) -> [RankedBook] {
    guard bookOrder == .mostPages else { return books }
    return books.enumerated().sorted { first, second in
      if first.element.isPartialMatch != second.element.isPartialMatch { return second.element.isPartialMatch }
      return (-first.element.matchingPages, first.offset) < (-second.element.matchingPages, second.offset)
    }.map(\.element)
  }

  fileprivate mutating func showMorePages() throws {
    guard let rankedBooks else { return }
    let store = try Store()
    for page in rankedPages.dropFirst(nextPage).prefix(resultsPerStep) {
      if let hit = try store.hit(for: page, rankedBooks.request) { pages.append(hit) } else { skippedUnavailable = true }
      nextPage += 1
    }
    hasMorePages = nextPage < rankedPages.count
  }

  fileprivate mutating func openBook(_ book: Hit) throws {
    guard let rankedBooks else { return }
    openedBook = book
    pages = []
    nextPage = 0
    hasMorePages = false
    // A book is read from front to back; its best page is already shown in the list.
    rankedPages = try Store().rankedPages(ofBook: book.sourceID, rankedBooks.request)
      .filter(\.isInText).sorted { $0.page < $1.page }
    matchingPages = rankedPages.count
    try showMorePages()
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
    } else {
      let request = try store.searchRequest([query])
      search.searchedWords = request.wordings.flatMap(\.terms)
      let ranked = try store.rankedBooks(request)
      search.rankedBooks = ranked
      search.matchingBooks = ranked.fullMatchCount
      search.partialMatchBooks = ranked.books.count - ranked.fullMatchCount
      try search.showMoreBooks()
      if ranked.books.count == 1, let onlyBook = search.books.first { try search.openBook(onlyBook) }
    }
    search.hasSearched = true
    return search
  }
}

extension LibraryModel {
  func find(_ query: String, page: Int) {
    updateSourceSearch(onFailure: SourceSearch()) { _ in try .found(query, page: page) }
  }

  func showMoreBooks() { changeSourceSearch { try $0.showMoreBooks() } }

  func sortBooks(by order: BookOrder) {
    changeSourceSearch { search in
      search.bookOrder = order
      search.books = []
      search.nextBook = 0
      try search.showMoreBooks()
    }
  }

  func openBook(_ book: Hit) { changeSourceSearch { try $0.openBook(book) } }

  func closeBook() {
    latestRequest = UUID()
    sourceSearch.isSearching = false
    sourceSearch.closeBook()
  }

  func showMorePages() { changeSourceSearch { try $0.showMorePages() } }

  private func changeSourceSearch(_ change: @escaping (inout SourceSearch) throws -> Void) {
    // Results on screen belong to an earlier search while a new one runs.
    guard !sourceSearch.isSearching else { return }
    updateSourceSearch(onFailure: sourceSearch) { current in
      var changed = current
      try change(&changed)
      return changed
    }
  }

  private func updateSourceSearch(
    onFailure fallback: SourceSearch, _ update: @escaping (SourceSearch) throws -> SourceSearch
  ) {
    let request = UUID()
    latestRequest = request
    problem = nil
    let current = sourceSearch
    // Earlier results stay on screen until the new ones are ready.
    sourceSearch.isSearching = true
    Task {
      do {
        let updated = try await Task.detached { try update(current) }.value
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
func highlighted(_ passage: String, words: [String]) -> AttributedString {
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
  var matches = [Range<String.Index>]()
  for word in words where !word.isEmpty {
    guard word.unicodeScalars.allSatisfy(\.isASCII) else {
      matches += ranges(of: word, isRegularExpression: false)
      continue
    }
    let whole = ranges(of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\w*", isRegularExpression: true)
    let start = NSRegularExpression.escapedPattern(for: String(word.prefix(max(4, (word.count + 1) / 2))))
    matches += whole.isEmpty && word.count > 4 ? ranges(of: "\\b" + start + "\\w*", isRegularExpression: true) : whole
  }
  var result = AttributedString()
  var position = passage.startIndex
  for match in matches.sorted(by: { $0.lowerBound < $1.lowerBound }) where match.lowerBound >= position {
    result += AttributedString(String(passage[position..<match.lowerBound]))
    var bold = AttributedString(String(passage[match]))
    bold.inlinePresentationIntent = .stronglyEmphasized
    bold.foregroundColor = .primary
    result += bold
    position = match.upperBound
  }
  return result + AttributedString(String(passage[position...]))
}
