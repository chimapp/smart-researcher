import AppKit
import Foundation

@main
struct AppTrial {
  @MainActor static func waitUntil(line: Int = #line, _ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw LibraryError(.unexpected, "Timed out waiting for the app at line \(line)")
  }

  /// 45 books, one of them with 41 matching sections, browsed 20 at a time.
  @MainActor static func checkNumberedLists(_ model: LibraryModel, folder: URL) async throws {
    func shortcuts(_ current: Int, of count: Int) -> [Int?] {
      ListSteps(itemCount: count * ListSteps.itemsPerStep, current: current).shortcuts
    }
    precondition(shortcuts(2, of: 3) == [1, 2, 3])
    precondition(shortcuts(1, of: 9) == [1, 2, 3, 4, 5, nil, 9])
    precondition(shortcuts(5, of: 9) == [1, nil, 4, 5, 6, nil, 9])
    precondition(shortcuts(8, of: 9) == [1, nil, 5, 6, 7, 8, 9])
    precondition(ListSteps(itemCount: 41, current: 3).shownItems == 41...41 && ListSteps(itemCount: 0).count == 0)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for number in 1...44 {
      try "An invented heron stands in marsh \(number).".write(
        to: folder.appendingPathComponent("Marsh \(number).txt"), atomically: true, encoding: .utf8)
    }
    let longSections = (1...41).map { "Heron \($0). " + String(repeating: "Invented reeds sway. ", count: 130) }
    try longSections.joined(separator: "\n").write(
      to: folder.appendingPathComponent("Long.txt"), atomically: true, encoding: .utf8)
    model.chooseFolder(folder)
    try await waitUntil { !model.isBusy }
    model.find("heron", page: 1)
    try await waitUntil { model.sourceSearch.hasSearched && !model.sourceSearch.isSearching }
    func showBooks(_ step: Int) async throws -> [String] {
      model.showBooks(step: step)
      try await waitUntil { !model.sourceSearch.isChangingList }
      precondition(model.sourceSearch.bookSteps.current == step)
      return model.sourceSearch.books.map(\.sourceID)
    }
    let first = model.sourceSearch.books.map(\.sourceID)
    let last = try await showBooks(3), second = try await showBooks(2)
    precondition(first.count == 20 && second.count == 20 && last.count == 5 && Set(first + second + last).count == 45)
    let firstAgain = try await showBooks(1)
    precondition(firstAgain == first, "going back shows the same books")
    _ = try await showBooks(3)
    model.sortBooks(by: .mostPages)
    try await waitUntil { !model.sourceSearch.isChangingList }
    precondition(model.sourceSearch.bookSteps.current == 1 && model.sourceSearch.books[0].filename == "Long.txt")
    _ = try await showBooks(2)
    let listed = model.sourceSearch.books.map(\.sourceID)
    model.sortBooks(by: .mostPages)
    try await waitUntil { !model.sourceSearch.isChangingList }
    model.openBook(model.sourceSearch.books[0])
    try await waitUntil { model.sourceSearch.openedBook != nil && !model.sourceSearch.isChangingList }
    precondition(model.sourceSearch.pages.map(\.page) == Array(1...20) && model.sourceSearch.pageSteps.count == 3)
    model.showPages(step: 3)
    try await waitUntil { !model.sourceSearch.isChangingList }
    precondition(model.sourceSearch.pages.map(\.page) == [41])
    model.closeBook()
    _ = try await showBooks(2)
    model.openBook(model.sourceSearch.books[3])
    try await waitUntil { model.sourceSearch.openedBook != nil && !model.sourceSearch.isChangingList }
    model.closeBook()
    precondition(
      model.sourceSearch.bookSteps.current == 2 && model.sourceSearch.books.map(\.sourceID) == listed,
      "closing a book returns to the same place in the list")
  }

  static func checkDistinctWordings() throws {
    let store = try Store()
    func meanings(_ queries: [String]) throws -> Int { try store.searchRequest(queries).wordings.count }
    for (queries, count) in [
      (["soil erosion", "erosion soil", "The Soil, of EROSION"], 1), (["Café", "CAFE"], 1),
      (["\"the café\" rain", "rain \u{201C}The CAFE\u{201D}"], 1), (["\"a b\" \"c d\"", "\"c d\" \"a b\""], 1),
      (["soil", "soil soil"], 2), (["soil erosion", "\"soil erosion\""], 2),
      (["\"soil erosion\"", "\"erosion soil\""], 2), (["\"soil erosion\"", "\"soil\" \"erosion\""], 2),
      (["\"soil and rain\"", "\"soil rain\""], 2), (["and", "the"], 2),
      (["10.5555/Fict.1", "doi:10.5555/fict.1"], 1), (["10.5555/fict.1", "10.5555/fict.2"], 2),
      (["ISBN 0-306-40615-2", "9780306406157"], 1),
    ] {
      let found = try meanings(queries)
      precondition(found == count, "\(queries) are \(found) different wordings, not \(count)")
    }
    let kept = try store.searchRequest(["The Café", "cafe"]).wordings
    precondition(kept.map(\.keywords) == [["Café"]] && kept[0].skippedWords == ["The"], "the first wording stays")
  }

  /// Each question is searched as its subject; the others stay as they were typed.
  static func checkQuestions() throws {
    let store = try Store()
    func parsed(_ query: String) throws -> Wording {
      let wordings = try store.searchRequest([query]).wordings
      precondition(wordings.count == 1)
      return wordings[0]
    }
    func isSame(_ first: Wording, _ second: Wording) -> Bool {
      first.keywords == second.keywords && first.phrases == second.phrases && first.skippedWords == second.skippedWords
        && first.references.map(\.label) == second.references.map(\.label)
    }
    for (question, subject) in [
      ("What is soil erosion", "soil erosion"), ("What are tectonic plates?", "tectonic plates"),
      ("  wHAT\u{00A0} IS  the water\ncycle  ?  ", "the water cycle"),
      ("Can you explain erosion?", "erosion"), ("Could you describe erosion", "erosion"),
      ("Could you please describe soil erosion?", "soil erosion"), ("Can you please explain erosion", "erosion"),
      ("Can you explain what soil erosion is?", "soil erosion"),
      ("Could you please describe what tectonic plates are?", "tectonic plates"),
      ("Can you explain what soil erosion does?", "what soil erosion does"),
      ("Can you explain what there is", "there"), ("What is what it is", "what it is"),
      ("What is not soil erosion?", "not soil erosion"),
      ("Can you explain \"weights and measures\"?", "\"weights and measures\""),
      ("What is \u{201C}all there is\u{201D}?", "\u{201C}all there is\u{201D}"),
      ("Can you explain what \"all there is\" is?", "\"all there is\""),
      ("Can you explain what \"all there is\"?", "what \"all there is\""),
      ("Can you explain what \u{201C}all there is", "what \u{201C}all there is"),
      ("Can you explain it \"at the mill\"?", "it \"at the mill\""),
      ("What is 10.5555/fict.2024.07?", "10.5555/fict.2024.07"),
      ("What is ISBN 0-306-40615-2?", "ISBN 0-306-40615-2"),
    ] {
      let found = try parsed(question), expected = try parsed(subject)
      precondition(isSame(found, expected), "\(question): \(found)")
    }
    for (query, keywords) in [
      ("Can you explain it?", ["Can", "you", "explain", "it"]), ("Can you explain?", ["Can", "you", "explain"]),
      ("What is that", ["What", "is", "that"]), ("What are these?", ["What", "are", "these"]),
      ("Can you explain what this is?", ["Can", "you", "explain", "what", "this", "is"]),
      ("Can you describe them and those?", ["Can", "you", "describe", "them", "those"]),
      ("you in modern poetry", ["you", "modern", "poetry"]), ("in the", ["in", "the"]),
      ("What's soil?", ["What", "soil"]), ("Explain soil", ["Explain", "soil"]),
      ("How is soil made?", ["How", "is", "soil", "made"]), ("Why is soil dark?", ["Why", "is", "soil", "dark"]),
      ("Whatever is soil", ["Whatever", "is", "soil"]), ("What isolates soil", ["What", "isolates", "soil"]),
      ("I ask what is soil", ["I", "ask", "what", "is", "soil"]),
    ] {
      let found = try parsed(query)
      precondition(found.keywords == keywords && found.phrases.isEmpty, "\(query) changed: \(found)")
    }
    let quoted = try parsed("\"can you explain\"")
    precondition(quoted.phrases == [["can", "you", "explain"]] && quoted.keywords.isEmpty)
    let repeated = try store.searchRequest(["Can you explain erosion?", "erosion", "What is EROSION"]).wordings
    precondition(repeated.map(\.keywords) == [["erosion"]], "a question and its subject are one wording")
  }

  /// Check a Source shows the same books, totals and bold words for a question as for its subject.
  @MainActor static func checkQuestionsOnScreen(_ library: LibraryModel) async throws {
    func shown(_ query: String) async throws -> [String] {
      library.find(query, page: 1)
      try await waitUntil { !library.sourceSearch.isSearching }
      let search = library.sourceSearch
      precondition(search.hasSearched && library.problem == nil)
      let passages = (search.books + search.pages).map { hit -> String in
        let marked = highlighted(
          hit.text, words: search.searchedWords, phrases: search.searchedPhrases, commonWords: search.skippedWords)
        let bold = marked.runs.filter { $0.inlinePresentationIntent != nil }.map { String(marked[$0.range].characters) }
        return "\(hit.id) \(hit.missingWord) \(bold)"
      }
      return ["\(search.matchingBooks) \(search.partialMatchBooks) \(search.matchingPages)"] + passages
    }
    for (question, subject) in [
      ("Can you explain soil?", "soil"), ("What is the shepherd?", "the shepherd"),
      ("Could you please describe what \"daily care\" is?", "\"daily care\""),
      ("Can you explain royal shepherd falconry?", "royal shepherd falconry"),
    ] {
      let found = try await shown(question), expected = try await shown(subject)
      precondition(found == expected && expected.count > 1, "\(question): \(found), not \(expected)")
    }
  }

  /// A citation copied from ChatGPT opens its page; anything else stays a search for words.
  @MainActor static func checkBookAndPage(_ library: LibraryModel) async throws {
    func opened(_ query: String) async throws -> [String] {
      library.find(query, page: 1)
      try await waitUntil { !library.sourceSearch.isSearching }
      let search = library.sourceSearch
      return search.books.isEmpty && search.openedBook == nil
        ? search.pages.map { "\($0.filename.prefix(8)) \($0.page)" } : ["words"]
    }
    func check(_ cases: [(String, [String])]) async throws {
      for (query, expected) in cases {
        let found = try await opened(query)
        precondition(found == expected, "\(query): \(found), not \(expected)")
      }
    }
    try await check([
      ("The Daily Table, p. 2", ["Author A 2"]), ("daily table PDF page 2", ["Author A 2"]),
      ("Author A, *The Daily Table* (2019), p. 40, PDF pp. 2\u{2013}3.", ["Author A 2"]),
      ("Invented Writer, \u{201C}A Chapter,\u{201D} in Author B - The Royal Staff, ed. Someone, p. 40 (PDF p. 2)", ["Author B 2"]),
      ("page 2 of The Royal Staff", ["Author B 2"]), ("Invented Writer, Royal Staff, p. 2", ["Author B 2"]),
      ("Invented Other Writer, Staff, p. 2", []), ("Author, Invented & Author, PDF p. 2", []),
      ("Soil 第 2 頁", ["Soil.pdf 2"]), ("soil.pdf p. 2", ["Soil.pdf 2"]),
      ("Author, PDF p. 2", ["Author A 2", "Author B 2"]),
      ("shepherd", ["words"]), ("shepherd p. 2", []), ("p. 2", []),
    ])
    // People write a page number in many ways, also right after a Chinese title.
    try await check([
      "p. 2", "p 2", "p.2", "P. 2", "p2", "pp. 2-3", "pp.2, 3", "p. 2 to 3", "p. 2ff.", "pg 2", "pg. 2", "pg2", "page 2", "page2", "Page: 2",
      "page no. 2", "page number 2", "page #2", "(p. 2)", "p. \u{FF12}", "PDF 2", "PDF2", "PDF p2", "PDF page: 2", "PDF page no. 2",
      "第 2 頁", "第2頁", "第2页", "2頁", "2 页", "頁2", "頁 2", "頁碼 2", "页码：2", "第２頁", "第二頁", "第2-3頁", "第 2 至 3 頁", "2–3頁",
      "PDF 第 2 頁", "，PDF第2頁", "PDF 頁 2", "PDF 2頁", "PDF 頁碼：2", "（PDF 第 2 頁）",
    ].map { ("The Daily Table \($0)", ["Author A 2"]) })
    try await check([
      ("《The Daily Table》PDF第2頁", ["Author A 2"]), ("第 2 頁，The Daily Table", ["Author A 2"]), ("p. 2, The Daily Table", ["Author A 2"]),
      ("The Daily Table, 2019, 2頁", ["Author A 2"]), ("soil p2", []), ("royal p2", []), ("The Daily Table 2", ["words"]), ("第 2 頁", []),
    ])
    library.find("Soil, p. 9", page: 1)
    try await waitUntil { library.problem != nil }
    precondition(library.problem?.code == .pageUnavailable, "a page the book does not have is named as the problem")

    let labelled = "UPDATE document_pages SET page_label=? WHERE page=? AND source_id=(SELECT source_id FROM documents WHERE path LIKE '%Daily Table%')"
    let store = try Store(writable: true)
    try store.run(labelled, ["2", "1"])
    try store.run(labelled, ["41", "2"])
    try await check([
      ("Daily Table, p. 41", ["Author A 2"]), ("Daily Table, p. 2", ["Author A 1", "Author A 2"]),
      ("Daily Table, p. 41 (PDF p. 2)", ["Author A 2"]), ("Daily Table, PDF p. 2", ["Author A 2"]),
    ])
    try store.run(labelled, ["xii", "1"])
    try await check([
      ("Daily Table, p. xii", ["Author A 1"]), ("Daily Table, pp. XII\u{2013}xiv", ["Author A 1"]), ("Daily Table 第 xii 頁", ["Author A 1"]),
    ])
    for page in ["1", "2"] { try store.run(labelled, ["", page]) }

    // Another book's title can hold the words that are this file's whole name.
    let setAttribution = "UPDATE documents SET attribution=? WHERE path LIKE '%Daily Table%'"
    let attribution = try store.run("SELECT attribution FROM documents WHERE path LIKE '%Daily Table%'")[0][0]
    try store.run(setAttribution, [attribution + " [soil]"])
    try await check([("Soil, p. 2", ["Soil.pdf 2"])])
    try store.run(setAttribution, [attribution])
  }

  @MainActor static func main() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["SR_TEST_HOME"] != nil, let readerPath = environment["SR_TEST_READER"] else {
      exit(2)
    }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let reader = URL(fileURLWithPath: readerPath)
    // Several models share this index, so none may start a check by itself.
    let library = LibraryModel(reader: reader, refreshesAutomatically: false)
    try await waitUntil { !library.isBusy }
    precondition(!library.hasFolder && library.indexBytes > 0)
    library.chooseFolder(folder)
    precondition(library.activity == .preparingFolder, "folder preparation runs in the background")
    try await waitUntil { !library.isBusy }
    precondition(
      !library.progress.isFindingFiles && library.progress.needsReading == 3 && library.progress.parsed == 3,
      "progress reports the reading phase")
    precondition(library.readingStartedAt != nil && library.secondsRemaining == nil)
    precondition(
      library.searchableFiles == 3 && library.problem == nil, library.problem?.errorDescription ?? "")
    library.find("soil", page: 1)
    try await waitUntil { library.sourceSearch.hasSearched && !library.sourceSearch.isSearching }
    var citation = library.sourceSearch.pages[0]
    precondition(
      library.sourceSearch.openedBook?.sourceID == citation.sourceID && !library.sourceSearch.canReturnToBooks,
      "a single matching book opens straight away")
    library.find("shepherd", page: 1)
    try await waitUntil { library.sourceSearch.hasSearched && !library.sourceSearch.isSearching }
    precondition(
      library.sourceSearch.matchingBooks == 2 && library.sourceSearch.books.count == 2 && library.sourceSearch.pages.isEmpty,
      "books are listed before their pages")
    let secondBook = library.sourceSearch.books[1]
    library.openBook(secondBook)
    try await waitUntil { library.sourceSearch.openedBook != nil }
    precondition(
      library.sourceSearch.matchingPages == 1 && library.sourceSearch.pages.map(\.id) == [secondBook.id]
        && library.sourceSearch.canReturnToBooks)
    library.closeBook()
    precondition(library.sourceSearch.openedBook == nil && library.sourceSearch.books.count == 2, "the list is still there")
    library.sortBooks(by: .mostPages)
    precondition(
      !library.sourceSearch.isSearching && library.sourceSearch.books.count == 2, "sorting keeps the list and is no new search")
    try await waitUntil { library.sourceSearch.bookOrder == .mostPages && !library.sourceSearch.isChangingList }
    precondition(library.sourceSearch.books.count == 2 && library.sourceSearch.bookSteps.count == 1)
    library.find("royal staff", page: 1)
    precondition(
      library.sourceSearch.isSearching && library.sourceSearch.books.count == 2, "earlier results stay while searching")
    library.sortBooks(by: .bestMatch)
    try await waitUntil { !library.sourceSearch.isSearching }
    precondition(
      library.sourceSearch.openedBook != nil && !library.sourceSearch.foundNothing,
      "sorting earlier results does not cancel a new search")
    func boldWords(
      _ passage: String, _ words: [String], phrases: [[String]] = [], commonWords: [String] = []
    ) -> [String] {
      let marked = highlighted(passage, words: words, phrases: phrases, commonWords: commonWords)
      return marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        .map { String(marked[$0.range].characters) }
    }
    precondition(boldWords("Two conditions, one Soil.", ["condition", "soil"]) == ["conditions", "Soil"])
    precondition(boldWords("虛構的三角洲研究", ["三角洲"]) == ["三角洲"])
    let quotation = "The rain, and to the soil it gives and takes. And more."
    let boldInQuotation = boldWords(quotation, ["rain", "soil", "gives"], commonWords: ["the", "and", "to"])
    precondition(
      boldInQuotation == ["The", "rain", "and", "to", "the", "soil", "gives", "and"],
      "common words of a search are bold beside its other words only: \(boldInQuotation)")
    let quoted = try Store().searchRequest(["\u{201C}The rain and the soil"]).wordings[0]
    precondition(
      quoted.keywords == ["rain", "soil"] && quoted.skippedWords == ["The", "and", "the"],
      "a quotation without its closing mark keeps its common words for bold text")
    let soilPhrase = [["the", "soil", "and", "the", "rain"]]
    let boldPhrase = boldWords("The soil, and\nthe rain. The soil dried and the rain went.", [], phrases: soilPhrase)
    precondition(boldPhrase == ["The soil, and\nthe rain"], "a quoted phrase is bold only as a whole: \(boldPhrase)")
    let boldInCutPhrase = boldWords("The town had the soil and the", [], phrases: soilPhrase)
    precondition(
      boldInCutPhrase == ["the", "soil", "and", "the"],
      "a phrase the passage cuts off is bold where its words stand together: \(boldInCutPhrase)")
    precondition(boldWords("虛構的三角洲研究", [], phrases: [["三角洲"]]) == ["三角洲"])
    precondition(boldWords("The soils of the soil.", [], phrases: [["soil"]]) == ["soil"], "a quoted word is exact")
    let boldBeside = boldWords("Rain on the soil and the rain.", ["rain"], phrases: [["the", "soil"]])
    precondition(boldBeside == ["Rain", "the soil", "rain"], "a phrase and a keyword: \(boldBeside)")
    precondition(boldWords("Costs (net) rose.", ["(net", "a+"]).count <= 1, "symbols in a search are plain text")
    let longPassage = String(repeating: "early words ", count: 40) + "famine " + String(repeating: "later words ", count: 40)
    let cut = shortened(longPassage, toBytes: 210, around: ["famine"])
    precondition(cut.contains("famine") && cut.utf8.count <= 210, "the searched word stays in a short passage")
    precondition(cut.split(separator: " ").allSatisfy { ["…", "early", "later", "words", "famine"].contains($0) }, cut)
    try checkDistinctWordings()
    try checkQuestions()
    try await checkQuestionsOnScreen(library)
    try await checkBookAndPage(library)
    library.showPreview(citation)
    precondition(library.preview?.document?.pageCount == 2)

    let relaunched = LibraryModel(reader: reader, refreshesAutomatically: false)
    precondition(relaunched.activity == .checkingIndex, "the startup check does not block the window")
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.progress.needsReading == 0, "unchanged PDFs need no reading")
    relaunched.scan(retryFailed: true)
    relaunched.pauseScan()
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.isPaused)
    relaunched.nextScan = .distantPast
    relaunched.refreshStatus()
    precondition(relaunched.isPaused && !relaunched.isScanning, "nothing starts by itself during a pause")
    relaunched.continueReading()
    precondition(!relaunched.isPaused, "continuing clears the pause")
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.scanStatus == "ready", relaunched.scanStatus)

    relaunched.scan(retryFailed: true, trigger: .check)
    precondition(relaunched.showsCheckProgress, "a requested check shows that it is running")
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.checkOutcome?.foundNothing == true, "a check with no changes says so")

    let pdfs = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL } ?? []
    guard let otherPDF = pdfs.first(where: { $0.pathExtension == "pdf" && $0.lastPathComponent != "Soil.pdf" })
    else { throw LibraryError(.unexpected, "The fixture needs a second PDF") }
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: otherPDF.path)
    relaunched.longWorkThreshold = 0
    relaunched.scan(trigger: .check)
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.pendingReading?.count == 1 && relaunched.readingToConfirm != nil
        && relaunched.scanStatus == awaitingApprovalStatus,
      "long work waits for consent: \(relaunched.scanStatus)")
    relaunched.scan()
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.pendingReading != nil, "an automatic check does not start long work")
    relaunched.startPendingReading()
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.pendingReading == nil && relaunched.checkOutcome == nil
        && relaunched.scanStatus == "ready", "consented reading finishes; a file saved again unchanged is not news")

    var pageBox = CGRect(x: 0, y: 0, width: 300, height: 400)
    let picture = CGContext(folder.appendingPathComponent("Picture.pdf") as CFURL, mediaBox: &pageBox, nil)!
    picture.beginPDFPage(nil)
    picture.fill(CGRect(x: 50, y: 50, width: 200, height: 300))
    picture.endPDFPage()
    picture.closePDF()
    relaunched.longWorkThreshold = 0.3
    // Choosing the folder again approves its files, but not pages whose reading time was unknown then.
    relaunched.chooseFolder(folder)
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.pendingReading?.count == 0 && (relaunched.pendingReading?.pagesToRecognize ?? 0) > 0
        && relaunched.searchableFiles == 3 && !relaunched.fileWarnings.contains { $0.path == "Picture.pdf" },
      "a new file is read at once; its waiting page asks for consent and is not listed as unsearchable")
    relaunched.startPendingReading()
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.pendingReading == nil && relaunched.scanStatus == "ready"
        && relaunched.fileWarnings.contains { $0.message == noTextWarning }, "a picture-only page is reported as such")
    try FileManager.default.removeItem(at: folder.appendingPathComponent("Picture.pdf"))
    relaunched.find("soil", page: 1)
    try await waitUntil { relaunched.sourceSearch.hasSearched && !relaunched.sourceSearch.isSearching }
    precondition(relaunched.sourceSearch.pages[0].sourceID == citation.sourceID, "choosing the same folder again keeps what was read")
    relaunched.longWorkThreshold = 0
    relaunched.requestSubjectPack(biblePack.id, on: true)
    precondition(
      relaunched.subjectPackToConfirm?.packID == biblePack.id && !relaunched.isBusy, "a long switch asks first")
    relaunched.subjectPackToConfirm = nil
    relaunched.longWorkThreshold = 60
    relaunched.requestSubjectPack(biblePack.id, on: true)
    precondition(relaunched.switchedOnPacks == [biblePack.id] && relaunched.activity == nil, "the switch moves in place")
    try await waitUntil { !relaunched.isBusy }
    relaunched.find("Psalm 23", page: 1)
    try await waitUntil { relaunched.sourceSearch.hasSearched && !relaunched.sourceSearch.isSearching }
    precondition(
      relaunched.sourceSearch.books.count == 2 && relaunched.sourceSearch.books.allSatisfy { !$0.citedReferences.isEmpty },
      "Check a Source finds pages by Bible reference")
    let sameVerse = try Store().searchRequest(["Ps 23:1", "Psalm 23:1", "Psalm 23:2", "1 John 4:8", "John 4:8"])
    precondition(
      sameVerse.referenceLabels == ["Psalms 23:1", "Psalms 23:2", "1 John 4:8", "John 4:8"] && sameVerse.wordings.count == 4,
      "references are compared by work and range")
    relaunched.requestSubjectPack(biblePack.id, on: false)
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.switchedOnPacks.isEmpty, "it turns off")
    relaunched.requestSubjectPack(biblePack.id, on: true)
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.switchedOnPacks == [biblePack.id], "and on again")
    relaunched.requestSubjectPack(biblePack.id, on: false)
    try await waitUntil { !relaunched.isBusy }

    relaunched.find("", page: 1)
    try await waitUntil { relaunched.problem != nil }
    precondition(relaunched.problem?.code == .invalidSearch, "errors carry a stable code")
    precondition(!relaunched.sourceSearch.isSearching, "a failed search stops the progress sign")
    relaunched.find(citation.sourceID, page: 2)
    try await waitUntil { relaunched.sourceSearch.hasSearched && !relaunched.sourceSearch.isSearching }
    precondition(relaunched.sourceSearch.pages.first?.text.contains("soil") == true)

    let (_, original) = try relaunched.originalFile(for: citation)
    precondition(original.path.hasPrefix(folder.resolvingSymlinksInPath().path + "/"))
    precondition(original.lastPathComponent == "Soil.pdf")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: original.path)
    precondition(
      (try? relaunched.originalFile(for: citation)) == nil, "A changed PDF must not open")

    // This reader opens files normally but never finishes a page image.
    let stuckReader = Storage.folder.appendingPathComponent("stuck-reader")
    try "#!/bin/sh\ncase \"$1\" in render|recognize) exec /bin/sleep 30;; esac\nexec '\(readerPath)' \"$@\"\n"
      .write(to: stuckReader, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuckReader.path)
    let waitingPDF = folder.appendingPathComponent("Waiting.pdf")
    let addedPDF = folder.appendingPathComponent("Added while paused.pdf")
    func writeWaitingPDF() {
      let waitingPage = CGContext(waitingPDF as CFURL, mediaBox: &pageBox, nil)!
      waitingPage.beginPDFPage(nil)
      waitingPage.fill(CGRect(x: 50, y: 50, width: 200, height: 300))
      waitingPage.endPDFPage()
      waitingPage.closePDF()
    }
    writeWaitingPDF()
    let pausing = LibraryModel(reader: stuckReader, refreshesAutomatically: false)
    try await waitUntil { pausing.progress.isRecognizing || (!pausing.isBusy && pausing.hasFolder) }
    if !pausing.isScanning { pausing.scan(trigger: .reading) }
    try await waitUntil { pausing.progress.isRecognizing }
    let pauseClicked = Date()
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    precondition(Date().timeIntervalSince(pauseClicked) < 3, "a pause does not wait for the pages being read")
    precondition(pausing.isPaused)
    try FileManager.default.copyItem(at: otherPDF, to: addedPDF)
    pausing.scan(retryFailed: true, trigger: .check)
    try await waitUntil { !pausing.isBusy }
    precondition(
      pausing.isPaused && pausing.checkOutcome?.added == 1 && pausing.readingToConfirm == nil
        && pausing.pendingReading == nil, "a check during a pause adds new files and stays paused")
    pausing.outcomeDisplaySeconds = 0.3
    pausing.checkForNewFiles()
    try await waitUntil { !pausing.isBusy }
    try await waitUntil { pausing.checkOutcome == nil }
    // Watches every moment, because a flash is over before an ordinary check of the end state.
    pausing.continueReading()
    precondition(!pausing.isPaused, "continuing ends the pause")
    let continued = Date()
    while Date().timeIntervalSince(continued) < 1.5 {
      precondition(
        pausing.isScanning && pausing.reading?.readsPages == true && !pausing.showsCheckProgress
          && pausing.checkOutcome == nil && !pausing.canChangeFolder && pausing.canCheckForNewFiles,
        "continuing shows only the progress bar, at once")
      try await Task.sleep(nanoseconds: 2_000_000)
    }
    precondition(pausing.progress.isRecognizing)
    pausing.outcomeDisplaySeconds = 1
    pausing.checkForNewFiles()
    while pausing.checkOutcome == nil {
      precondition(
        pausing.reading?.readsPages == true && pausing.showsCheckProgress,
        "the progress bar stays while a check runs")
      try await Task.sleep(nanoseconds: 2_000_000)
    }
    precondition(pausing.checkOutcome?.foundNothing == true && !pausing.showsCheckProgress)
    pausing.outcomeDisplaySeconds = 2
    let firstShown = Date()
    pausing.checkForNewFiles()
    precondition(pausing.checkOutcome == nil, "a new check clears the earlier message")
    try await waitUntil { pausing.checkOutcome != nil }
    while Date().timeIntervalSince(firstShown) < 2.3 {
      precondition(pausing.checkOutcome != nil, "an earlier message's timer leaves the next message alone")
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    try await waitUntil { pausing.checkOutcome == nil }
    pausing.outcomeDisplaySeconds = 8
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    pausing.checkForNewFiles()
    pausing.continueReading()
    try await waitUntil { pausing.progress.isRecognizing }
    precondition(!pausing.isPaused, "continuing during a check is not lost")
    precondition(pausing.canCheckForNewFiles, "a check is possible during hours of page reading")
    precondition(!pausing.canChangeFolder, "changing or removing the folder needs a pause first")
    let secondPDF = folder.appendingPathComponent("Added while reading.pdf")
    try FileManager.default.copyItem(at: otherPDF, to: secondPDF)
    pausing.checkForNewFiles()
    try await waitUntil { pausing.checkOutcome?.added == 1 && pausing.progress.isRecognizing }
    precondition(!pausing.isPaused && pausing.problem == nil, "the page reading carries on after the check")
    pausing.checkForNewFiles()
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    precondition(pausing.isPaused, "a pause wins over a check asked for just before")
    try FileManager.default.removeItem(at: waitingPDF)

    let movedFolder = folder.appendingPathComponent("Moved")
    try FileManager.default.createDirectory(at: movedFolder, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: secondPDF, to: movedFolder.appendingPathComponent("Moved.pdf"))
    pausing.checkForNewFiles()
    try await waitUntil { !pausing.isBusy }
    precondition(pausing.checkOutcome == CheckOutcome(added: 0, changed: 0, removed: 1), "a moved file is not new")
    try FileManager.default.removeItem(at: movedFolder)
    try FileManager.default.removeItem(at: addedPDF)

    pausing.scan()
    precondition(pausing.isScanning && !pausing.showsCheckProgress && pausing.canCheckForNewFiles)
    pausing.checkForNewFiles()
    precondition(pausing.showsCheckProgress, "a click during a quiet automatic check shows that it is running")
    try await waitUntil { !pausing.isBusy }
    precondition(pausing.checkOutcome != nil, "and reports the result")
    var otherWriter = IndexLock(waitingUpTo: 1)
    precondition(otherWriter != nil)
    pausing.checkForNewFiles()
    try await waitUntil { !pausing.isBusy }
    otherWriter = nil
    precondition(!IndexLock.isHeld)
    precondition(pausing.problem?.code == .indexBusy, "a check that cannot start says so")

    let replacementFolder = folder.deletingLastPathComponent().appendingPathComponent("Replacement folder")
    try FileManager.default.createDirectory(at: replacementFolder, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: otherPDF, to: replacementFolder.appendingPathComponent("Replacement.pdf"))
    do {
      let page = CGContext(waitingPDF as CFURL, mediaBox: &pageBox, nil)!
      page.beginPDFPage(nil)
      page.fill(CGRect(x: 50, y: 50, width: 200, height: 300))
      page.endPDFPage()
      page.closePDF()
    }
    func rows(_ table: String) throws -> Int { Int(try Store().run("SELECT count(*) FROM \(table)")[0][0]) ?? -1 }
    func readPagesUntilStuck() async throws {
      pausing.chooseFolder(folder)
      try await waitUntil { !pausing.isBusy || pausing.progress.isRecognizing }
      if !pausing.isScanning { pausing.startPendingReading() }
      try await waitUntil { pausing.progress.isRecognizing }
    }
    try await readPagesUntilStuck()
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    let filesBefore = pausing.totalFiles
    precondition(pausing.isPaused && pausing.canChangeFolder, "a pause allows changing or removing the folder")
    pausing.chooseFolder(folder.appendingPathComponent("No such folder"))
    try await waitUntil { !pausing.isBusy }
    precondition(
      pausing.problem?.code == .folderUnavailable && pausing.isPaused && pausing.totalFiles == filesBefore,
      "a folder change that fails keeps the pause and what was read")
    pausing.problem = nil
    pausing.chooseFolder(replacementFolder)
    try await waitUntil { !pausing.isBusy }
    precondition(
      !pausing.isPaused && pausing.problem == nil && pausing.scanStatus == "ready" && pausing.totalFiles == 1,
      "changing the folder during a pause reads the new one")
    let waitingAfterChange = try rows("pages_to_recognize")
    precondition(waitingAfterChange == 0, "nothing of the earlier folder is left waiting")

    // Reading can begin while the question about removing the folder is already open.
    try await readPagesUntilStuck()
    let removeClicked = Date()
    pausing.chooseFolder(nil)
    try await waitUntil { !pausing.isBusy }
    precondition(Date().timeIntervalSince(removeClicked) < 3, "removing does not wait for the pages being read")
    precondition(!pausing.hasFolder && !pausing.isPaused && pausing.pendingReading == nil && pausing.problem == nil)
    for table in ["documents", "text_search", "pages_to_recognize"] {
      let left = try rows(table)
      precondition(left == 0, "removing the folder leaves nothing in \(table)")
    }
    try FileManager.default.removeItem(at: waitingPDF)
    try FileManager.default.removeItem(at: replacementFolder)

    // Each file takes a moment, so the pause lands between files.
    let slowReader = Storage.folder.appendingPathComponent("slow-reader")
    try "#!/bin/sh\nsleep 0.2\nexec '\(readerPath)' \"$@\"\n".write(to: slowReader, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowReader.path)
    let counting = LibraryModel(reader: slowReader, refreshesAutomatically: false)
    try await waitUntil { !counting.isBusy }
    counting.chooseFolder(folder)
    try await waitUntil { counting.progress.handled >= 1 || counting.problem != nil }
    precondition(counting.problem == nil && counting.isScanning, counting.problem?.errorDescription ?? "reading ended early")
    let filesToRead = counting.filesToRead
    counting.pauseScan()
    try await waitUntil { !counting.isBusy }
    counting.continueReading()
    try await waitUntil { counting.progress.needsReading > 0 && !counting.progress.isFindingFiles }
    precondition(
      counting.progress.needsReading < filesToRead && counting.filesToRead == filesToRead && counting.filesRead >= 1,
      "the file count carries on after a pause")
    try await waitUntil { !counting.isBusy }
    precondition(counting.scanStatus == "ready" && !counting.isPaused)
    // Removing the folder emptied the index, so every file has a new source ID.
    relaunched.find("soil", page: 1)
    try await waitUntil { relaunched.sourceSearch.hasSearched && !relaunched.sourceSearch.isSearching }
    citation = relaunched.sourceSearch.pages[0]

    let searchableBefore = relaunched.searchableFiles
    let restrictedPDF = folder.appendingPathComponent("Restricted.pdf")
    let restrictions = [kCGPDFContextOwnerPassword: "fictional-owner", kCGPDFContextAllowsCopying: false] as CFDictionary
    let restricted = CGContext(restrictedPDF as CFURL, mediaBox: &pageBox, restrictions)!
    restricted.beginPDFPage(nil)
    restricted.textPosition = CGPoint(x: 20, y: 200)
    CTLineDraw(
      CTLineCreateWithAttributedString(NSAttributedString(string: "A fictional saffron ledger from the archive")), restricted)
    restricted.endPDFPage()
    restricted.closePDF()
    relaunched.scan(trigger: .check)
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.copyRestrictedPaths == ["Restricted.pdf"] && relaunched.searchableFiles == searchableBefore + 1
        && relaunched.fileWarnings.isEmpty, "a PDF marked no copying is read without asking, and listed")

    // Files found by themselves count at once, and nothing says "Done" while their pages are still being read.
    writeWaitingPDF()
    try FileManager.default.copyItem(at: otherPDF, to: addedPDF)
    let arriving = LibraryModel(reader: stuckReader, refreshesAutomatically: false)
    try await waitUntil { arriving.progress.isRecognizing }
    let pagesStarted = Date()
    while Date().timeIntervalSince(pagesStarted) < 1 {
      precondition(arriving.checkOutcome == nil, "nothing is reported as done while pages are still being read")
      try await Task.sleep(nanoseconds: 2_000_000)
    }
    precondition(arriving.searchableFiles == searchableBefore + 2, "files read so far are searchable during the page reading")
    arriving.pauseScan()
    try await waitUntil { !arriving.isBusy }
    for file in [waitingPDF, addedPDF, restrictedPDF] { try FileManager.default.removeItem(at: file) }

    try await checkNumberedLists(relaunched, folder: folder.deletingLastPathComponent().appendingPathComponent("Many files"))
    relaunched.chooseFolder(nil)
    try await waitUntil { !relaunched.isBusy }
    precondition(!relaunched.hasFolder)

    let connector = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("mcp")
    try checkConnector(at: connector)
    do {
      try checkConnector(at: URL(fileURLWithPath: "/usr/bin/true"), timeout: 3)
      preconditionFailure("a connector without tools must fail the test")
    } catch let failure as LibraryError {
      precondition(failure.code == .connectorNotResponding, failure.code.rawValue)
    }

    let pdfsBefore = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
    let removed = await relaunched.removeAllData()
    precondition(removed && !FileManager.default.fileExists(atPath: Storage.folder.path), "uninstall removes app data")
    let pdfsAfter = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
    precondition(pdfsAfter == pdfsBefore, "uninstall leaves the PDFs untouched")
    print("PASS: desktop model selects, indexes, previews, reopens, checks, asks before long reads, pauses at once and stays paused during a check, checks for new files during page reading, changes and removes the folder during a pause, switches reference search, reads PDFs marked no copying, codes errors, forgets, tests the connector and uninstalls")
  }
}
