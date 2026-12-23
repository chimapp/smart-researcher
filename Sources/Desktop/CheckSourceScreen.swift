import SwiftUI

struct CheckSourceScreen: View {
  @ObservedObject var model: LibraryModel
  let text: Localizer
  @Binding var query: String
  @Binding var pageNumber: String
  /// Scrolls to a book in the list, or to the top when nil.
  var scrollToBook: (String?) -> Void = { _ in }

  private var search: SourceSearch { model.sourceSearch }
  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var queryIsSourceID: Bool { trimmedQuery.count == 16 && trimmedQuery.allSatisfy(\.isHexDigit) }
  private var canFind: Bool {
    model.hasFolder && !trimmedQuery.isEmpty && (!queryIsSourceID || (Int(pageNumber) ?? 0) >= 1)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 10) {
        TextField(text("Book and page, or words to find", "書名和頁碼，或要找的字詞"), text: $query)
          .textFieldStyle(.roundedBorder)
          .overlay(alignment: .trailing) {
            // Inside the field, so nothing moves when it comes and goes.
            if search.isSearching { ProgressView().controlSize(.small).padding(.trailing, 8) }
          }
        if queryIsSourceID {
          Text(text("Page or section", "頁碼或段落")).foregroundStyle(.secondary)
          TextField("", text: $pageNumber).textFieldStyle(.roundedBorder).frame(width: 64)
        }
        Button(text("Find", "搜尋")) { model.find(trimmedQuery, page: Int(pageNumber) ?? 1) }
          .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(!canFind)
      }.controlSize(.large)
      if !model.hasFolder {
        emptyState(icon: "folder", message: text("Choose your academic folder in Library first.", "請先在「資料庫」選擇學術資料夾。"))
      } else if search.foundNothing {
        emptyState(
          icon: "magnifyingglass",
          message: queryIsSourceID
            ? text("Nothing found. Check the code and page number.", "找不到結果，請檢查來源編號和頁碼。")
            : text("Nothing found. Try fewer or different words.", "找不到結果，請減少字詞或換個說法。"))
      } else if !search.hasSearched {
        emptyState(
          icon: "doc.text.magnifyingglass",
          message: text("Type a book and page from ChatGPT, such as “Book title, PDF p. 12”, to see the page,\nor type words to see which books mention them.",
                        "輸入 ChatGPT 提供的書名和頁碼，例如「書名，PDF 第 12 頁」，查看該頁；\n或輸入字詞，看看哪些書提到。"))
      } else if let book = search.openedBook {
        openedBook(book)
      } else if !search.pages.isEmpty && search.books.isEmpty {
        ForEach(search.pagesByBook, id: \.first!.sourceID) { pages in
          bookHeader(pages[0])
          RowList(items: pages) { hit in pageRow(hit, passage: AttributedString(String(hit.text.prefix(400))), lines: 4) }
        }
      } else {
        bookList
      }
      if search.skippedUnavailable {
        Text(text("Some results are left out because their files can't be opened right now.",
                  "部分結果的檔案目前無法開啟，因此沒有顯示。"))
          .font(.callout).foregroundStyle(.secondary)
      }
    }
    // After the new rows are in place; clicked at the bottom, they would otherwise start out of sight.
    .onChange(of: [search.bookStep, search.pageStep]) { scrollToBook(nil) }
  }

  private var bookTotal: String {
    let full = search.matchingBooks
    let partial = search.partialMatchBooks
    if full == 0 {
      return partial == 1
        ? text("No book has all these words together. 1 book has most of them.", "沒有書同時提到所有字詞，有 1 本提到大部分。")
        : text("No book has all these words together. \(partial) books have most of them.", "沒有書同時提到所有字詞，有 \(partial) 本提到大部分。")
    }
    let found = full == 1 ? text("1 book mentions this", "1 本書提到") : text("\(full) books mention this", "\(full) 本書提到")
    return partial == 0 ? found : found + text(", \(partial) more with most of the words", "，另有 \(partial) 本提到大部分字詞")
  }

  @ViewBuilder private var bookList: some View {
    HStack {
      Text(bookTotal).font(.headline)
      Spacer()
      if search.bookSteps.itemCount > 1 {
        Picker(text("Sort", "排序"), selection: Binding(get: { search.bookOrder }, set: { model.sortBooks(by: $0) })) {
          Text(text("Best match", "最相關")).tag(BookOrder.bestMatch)
          Text(text("Most pages", "最多頁")).tag(BookOrder.mostPages)
        }.fixedSize()
      }
    }
    RowList(items: search.books) { book in bookRow(book).id(book.sourceID) }
    StepBar(
      steps: search.bookSteps, text: text,
      caption: { text("Showing \($0) of \($1) books", "第 \($0) 本，共 \($1) 本") }, show: model.showBooks)
  }

  /// A book found only by its title has no pages to list, so its row opens the file.
  private func bookRow(_ book: Hit) -> some View {
    let isTitleOnly = book.matchingPages == 0
    return Button {
      if isTitleOnly {
        model.openInDefaultViewer(book)
      } else {
        model.openBook(book)
        scrollToBook(nil)
      }
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(book.title).font(.headline).lineLimit(1)
            Spacer(minLength: 8)
            rowAction(isTitleOnly ? openInViewerLabel(for: book, text) : mentionCount(book, text))
          }
          publicationLine(book)
        }
        if isTitleOnly {
          Text(text("Only the title or a heading mentions this", "只有書名或標題提到")).foregroundStyle(.secondary)
        } else {
          Text(highlightedPassage(book)).foregroundStyle(.secondary).lineLimit(2)
        }
        missingWordNote(book)
      }
    }
    .buttonStyle(RowButtonStyle(verticalPadding: 14))
  }

  private func bookHeader(_ book: Hit, mentions: String = "") -> some View {
    HStack(spacing: 10) {
      if search.canReturnToBooks {
        Button {
          model.closeBook()
          scrollToBook(book.sourceID)
        } label: {
          Image(systemName: "chevron.left").font(.body.weight(.semibold)).frame(width: 14, height: 18)
        }
        .buttonStyle(SecondaryButtonStyle()).keyboardShortcut("[", modifiers: .command)
        .help(text("Back to all books", "返回所有書")).accessibilityLabel(text("Back to all books", "返回所有書"))
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(book.title).font(.headline).lineLimit(2)
        publicationLine(book)
        if !mentions.isEmpty { Text(mentions).font(.callout).foregroundStyle(.secondary) }
      }
      Spacer(minLength: 8)
      Button(openInViewerLabel(for: book, text)) { model.openInDefaultViewer(book) }
        .buttonStyle(SecondaryButtonStyle()).help(findInOriginalHint(book, text))
    }
  }

  @ViewBuilder private func openedBook(_ book: Hit) -> some View {
    bookHeader(book, mentions: mentionTotal(book))
    if !search.foundOnlyInTitle {
      RowList(items: search.pages) { hit in pageRow(hit, passage: highlightedPassage(hit), lines: 2) }
    }
    StepBar(
      steps: search.pageSteps, text: text,
      caption: {
        book.format.hasFixedPages
          ? text("Showing \($0) of \($1) pages", "第 \($0) 筆，共 \($1) 頁")
          : text("Showing \($0) of \($1) sections", "第 \($0) 筆，共 \($1) 段")
      }, show: model.showPages)
  }

  @ViewBuilder private func publicationLine(_ book: Hit) -> some View {
    let line = publicationSummary(book.publication, text)
    if !line.isEmpty { Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(line) }
  }

  private func pageRow(_ hit: Hit, passage: AttributedString, lines: Int) -> some View {
    Button { model.showPreview(hit) } label: {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(locationLabel(hit, text)).font(.callout.weight(.medium)).monospacedDigit()
          .frame(width: 84, alignment: .leading)
        VStack(alignment: .leading, spacing: 3) {
          if !hit.format.hasFixedPages && !hit.pageLabel.isEmpty {
            Text(hit.pageLabel).font(.callout.weight(.medium)).lineLimit(1)
          }
          Text(passage).foregroundStyle(.secondary).lineLimit(lines)
          missingWordNote(hit)
        }
        Spacer(minLength: 8)
        rowAction(text("View", "查看"))
      }
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityHint(hit.format.hasFixedPages ? text("Shows the page", "顯示頁面") : text("Shows the section", "顯示段落"))
  }

  private func rowAction(_ label: String) -> some View {
    HStack(spacing: 4) {
      Text(label).font(.callout.weight(.medium))
      Image(systemName: "chevron.right").font(.caption.weight(.semibold))
    }.foregroundStyle(Palette.accent).fixedSize()
  }

  /// About two lines around the searched words, which are shown in bold.
  private func highlightedPassage(_ hit: Hit) -> AttributedString {
    highlighted(
      shortened(hit.text, toBytes: 210, around: search.searchedWords + search.searchedPhrases.joined()),
      words: search.searchedWords, phrases: search.searchedPhrases, commonWords: search.skippedWords)
  }

  private func mentionTotal(_ book: Hit) -> String {
    let count = search.matchingPages
    if count == 0 { return text("Only the title or a heading mentions this", "只有書名或標題提到") }
    if book.format.hasFixedPages {
      return count == 1 ? text("1 page mentions this", "1 頁提到") : text("\(count) pages mention this", "\(count) 頁提到")
    }
    return count == 1 ? text("1 section mentions this", "1 段提到") : text("\(count) sections mention this", "\(count) 段提到")
  }

  private func emptyState(icon: String, message: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
      Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity).padding(.vertical, 48)
  }

  @ViewBuilder private func missingWordNote(_ hit: Hit) -> some View {
    if !hit.missingWord.isEmpty {
      Text(text("Missing “\(hit.missingWord)”", "缺少「\(hit.missingWord)」")).font(.callout).foregroundStyle(.secondary)
    }
  }
}

/// « ‹ 1 2 3 … 9 › » under a list that is longer than one step.
private struct StepBar: View {
  let steps: ListSteps
  let text: Localizer
  let caption: (_ shown: String, _ total: Int) -> String
  let show: (Int) -> Void

  var body: some View {
    if steps.count > 1 {
      HStack(spacing: 4) {
        Text(caption(shownItems(steps), steps.itemCount)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        Spacer(minLength: 12)
        arrow("chevron.left.2", text("First", "最前"), to: 1)
        arrow("chevron.left", text("Previous", "上一組"), to: steps.current - 1)
        ForEach(Array(steps.shortcuts.enumerated()), id: \.offset) { _, step in
          if let step {
            Button("\(step)") { if step != steps.current { show(step) } }
              .buttonStyle(StepButtonStyle(isCurrent: step == steps.current))
              .help(shownItems(ListSteps(itemCount: steps.itemCount, current: step)))
              .accessibilityAddTraits(step == steps.current ? .isSelected : [])
          } else {
            Text("…").foregroundStyle(.secondary).frame(minWidth: 30).accessibilityHidden(true)
          }
        }
        arrow("chevron.right", text("Next", "下一組"), to: steps.current + 1)
        arrow("chevron.right.2", text("Last", "最後"), to: steps.count)
      }
    }
  }

  private func shownItems(_ steps: ListSteps) -> String {
    let shown = steps.shownItems
    return shown.count == 1 ? "\(shown.lowerBound)" : "\(shown.lowerBound)–\(shown.upperBound)"
  }

  private func arrow(_ icon: String, _ label: String, to step: Int) -> some View {
    Button { show(step) } label: { Image(systemName: icon).font(.callout.weight(.semibold)) }
      .buttonStyle(StepButtonStyle()).disabled(step == steps.current || !(1...steps.count).contains(step))
      .help(label).accessibilityLabel(label)
  }
}

/// Author, publisher and year, leaving out what the file does not state.
func publicationSummary(_ publication: PublicationDetails, _ text: Localizer) -> String {
  let first = publication.firstPublishedYear
  let year = first.isEmpty
    ? publication.year : text("\(publication.year) (first published \(first))", "\(publication.year)（初版 \(first)）")
  return [publication.author, publication.publisher, year].filter { !$0.isEmpty }.joined(separator: " · ")
}

/// How often a listed book mentions the search.
func mentionCount(_ book: Hit, _ text: Localizer) -> String {
  let count = book.matchingPages ?? 0
  if count == 0 { return text("Title only", "只有書名") }
  let atLeast = book.matchingPagesIsMinimum ? "+" : ""
  if book.format.hasFixedPages {
    return count == 1 && atLeast.isEmpty ? text("1 page", "1 頁") : text("\(count)\(atLeast) pages", "\(count)\(atLeast) 頁")
  }
  return count == 1 && atLeast.isEmpty ? text("1 section", "1 段") : text("\(count)\(atLeast) sections", "\(count)\(atLeast) 段")
}

@MainActor func openInViewerLabel(for hit: Hit, _ text: Localizer) -> String {
  guard let viewer = LibraryModel.defaultViewerName(for: hit.format) else { return text("Open File", "開啟檔案") }
  return text("Open in \(viewer)", "用\(viewer)開啟")
}

func locationLabel(_ hit: Hit, _ text: Localizer) -> String {
  hit.format.hasFixedPages
    ? text("Page \(hit.page)", "第 \(hit.page) 頁") : text("Section \(hit.page)", "第 \(hit.page) 段")
}

/// Sections exist only in Smart Researcher, so the researcher finds the passage in the original by its chapter.
func findInOriginalHint(_ hit: Hit, _ text: Localizer) -> String {
  if hit.format.hasFixedPages {
    return text("Opens the whole file. Go to page \(hit.page).", "開啟整個檔案，請前往第 \(hit.page) 頁。")
  }
  if hit.pageLabel.isEmpty {
    return text("Opens the whole file. Search it for a phrase from the passage.", "開啟整個檔案，請搜尋段落中的字句。")
  }
  return text("Opens the whole file. Look in “\(hit.pageLabel)”.", "開啟整個檔案，請查看「\(hit.pageLabel)」。")
}

struct PagePreviewSheet: View {
  let preview: Preview
  let model: LibraryModel
  let text: Localizer

  private var previewCaption: String {
    let hit = preview.hit
    if hit.format.hasFixedPages {
      return text("Page \(hit.page) of the PDF file. The printed page number may differ.",
                  "PDF 檔案第 \(hit.page) 頁，書上印的頁碼可能不同。")
    }
    let chapter = hit.pageLabel.isEmpty ? "" : text(" in “\(hit.pageLabel)”", "，位於「\(hit.pageLabel)」")
    return text("Section \(hit.page)\(chapter). This file has no fixed pages; cite the chapter.",
                "第 \(hit.page) 段\(chapter)。這個檔案沒有固定頁碼，請引用章節。")
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(preview.hit.title).font(.headline).lineLimit(1)
          Text(previewCaption).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button(openInViewerLabel(for: preview.hit, text)) { model.openInDefaultViewer(preview.hit) }
          .buttonStyle(SecondaryButtonStyle())
        Button(text("Done", "完成")) { model.preview = nil }.buttonStyle(PrimaryButtonStyle())
          .keyboardShortcut(.cancelAction)
      }.padding(16)
      Divider()
      if preview.document != nil {
        PDFPageView(preview: preview)
      } else {
        ScrollView {
          Text(preview.hit.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
      }
    }
    .tint(Palette.accent)
    .frame(minWidth: 600, minHeight: 480)
    .frame(
      width: min(820, (NSScreen.main?.visibleFrame.width ?? 950) * 0.8),
      height: min(850, (NSScreen.main?.visibleFrame.height ?? 850) * 0.78))
  }
}
