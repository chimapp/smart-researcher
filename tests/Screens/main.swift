import AppKit
import SwiftUI

/// Renders window states to PNG inside this process, so no screen recording permission is needed.
@MainActor
func render<Content: View>(_ view: Content, width: CGFloat, height: CGFloat, to file: URL) throws {
  let host = NSHostingView(rootView: view.frame(width: width, height: height))
  host.frame = CGRect(x: 0, y: 0, width: width, height: height)
  let window = NSWindow(
    contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.appearance = NSAppearance(named: .aqua)
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  RunLoop.main.run(until: Date().addingTimeInterval(0.5))
  guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
  host.cacheDisplay(in: host.bounds, to: bitmap)
  try bitmap.representation(using: .png, properties: [:])?.write(to: file)
}

@MainActor
enum ShotSettings {
  /// What the Check a Source field holds: a source code, or words to find.
  static var checkQuery = "7F1EE0CFDA054F58"
}

func sampleHit(
  _ title: String, page: Int, text: String, format: String = "pdf", chapter: String = "", author: String = "",
  publisher: String = "", year: String = "", firstPublishedYear: String = "", matchingPages: Int? = nil, missingWord: String = ""
) -> Hit {
  var hit = Hit(
    sourceID: String(title.utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) }, radix: 16, uppercase: true),
    path: "Shelf/\(title).\(format)", title: title, page: page, text: text,
    fileIdentity: "", warning: "")
  hit.pageLabel = chapter
  hit.publication = PublicationDetails(
    author: author, publisher: publisher, year: year, firstPublishedYear: firstPublishedYear)
  hit.matchingPages = matchingPages
  hit.missingWord = missingWord
  return hit
}

@MainActor
func run() async throws {
  guard ProcessInfo.processInfo.environment["SR_TEST_HOME"] != nil else { exit(2) }
  let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  _ = NSApplication.shared
  NSApp.setActivationPolicy(.prohibited)
  let model = LibraryModel(
    reader: URL(fileURLWithPath: "/usr/bin/false"), refreshesAutomatically: false)
  while model.isBusy { try await Task.sleep(nanoseconds: 50_000_000) }

  var shownVersion: String?
  func window(
    _ name: String, chinese: Bool = false, section: Section = .library, height: CGFloat = 640,
    expanded: Set<LibraryPart> = []
  ) throws {
    let state = WindowState()
    state.section = section
    state.expandedLibraryParts = expanded
    state.query = section == .checkSource ? ShotSettings.checkQuery : ""
    state.pageNumber = section == .checkSource && ShotSettings.checkQuery.allSatisfy(\.isHexDigit) ? "42" : ""
    try render(
      MainWindow(model: model, useChinese: .constant(chinese), state: state, version: shownVersion), width: 760, height: height,
      to: output.appendingPathComponent(name + ".png"))
  }

  if CommandLine.arguments.contains("--site") {
    try renderSiteScreens(model: model, window: window)
    print("Rendered download page screens to \(output.path)")
    return
  }

  try window("01-first-run")
  try window("02-connect", section: .connect, height: 820)
  try window("02-connect-zh", chinese: true, section: .connect, height: 820)
  try render(
    ScrollView { ConnectScreen(model: model, text: Localizer(useChinese: false), isChatGPTInstalled: false).padding(40) }
      .background(Palette.page),
    width: 760, height: 700, to: output.appendingPathComponent("02-connect-no-chatgpt.png"))
  model.connectorCheck = .working
  model.lastToolRequest = Date()
  try window("02-connect-tested", section: .connect, height: 900)
  model.connectorCheck = nil
  model.lastToolRequest = nil

  model.folderPath = "/Fictional/Research Library"
  model.isScanning = true
  model.progress = ScanProgress(
    isFindingFiles: false, checked: 63, total: 402, parsed: 63, needsReading: 402,
    currentFile: "Fictional work 061.pdf")
  model.reading = ReadingStatus(readsPages: false, done: 63, total: 402, secondsRemaining: 215)
  try window("03-reading")
  model.progress = ScanProgress(
    isFindingFiles: false, checked: 402, total: 402, parsed: 402, needsReading: 402,
    currentFile: "Fictional scanned lectures.pdf", isRecognizing: true, pagesToRecognize: 860, pagesRecognized: 216)
  model.reading = ReadingStatus(readsPages: true, done: 216, total: 860, secondsRemaining: 268)
  try window("03-reading-pages")
  try window("03-reading-pages-zh", chinese: true)
  model.checkOutcome = CheckOutcome(added: 2, changed: 0, removed: 0)
  try window("03-reading-pages-after-check-zh", chinese: true)
  model.checkOutcome = nil
  model.showsCheckProgress = true
  try window("03-reading-pages-checking-zh", chinese: true)
  model.showsCheckProgress = false
  model.reading = nil

  model.isScanning = false
  model.totalFiles = 402
  model.searchableFiles = 399
  model.lastScan = Date()
  model.indexBytes = 3_800_000
  model.scanStatus = "ready"
  model.pendingReading = ReadingEstimate(count: 1250, seconds: 840)
  try window("04-waiting-for-consent")
  try window("04-waiting-for-consent-zh", chinese: true)
  model.pendingReading = ReadingEstimate(count: 0, pagesToRecognize: 860, seconds: 430)
  try window("04-waiting-for-pages")
  model.pendingReading = ReadingEstimate(count: 12, pagesToRecognize: 860, seconds: 450)
  try window("04-waiting-for-files-and-pages-zh", chinese: true)
  model.pendingReading = nil

  model.checkOutcome = CheckOutcome(added: 0, changed: 0, removed: 0)
  try window("05-checked-nothing-new")
  model.showsCheckProgress = true
  try window("05-checking")
  model.showsCheckProgress = false
  model.checkOutcome = CheckOutcome(added: 3, changed: 1, removed: 1)
  try window("05-checked-changes-zh", chinese: true)
  model.checkOutcome = nil

  model.fileWarnings = [
    FileWarning(path: "Shelf 1/Scanned lecture notes.pdf", message: noTextWarning),
    FileWarning(path: "Shelf 2/Publisher edition.epub", message: "Locked or copying restricted"),
    FileWarning(path: "Shelf 3/Online only.pdf", message: notDownloadedWarning),
    FileWarning(path: "Shelf 4/Field guide.mobi", message: kindleWarning),
  ]
  try window("06-ready")
  shownVersion = "0.4.0"
  try window("06-ready-version")
  try window("06-ready-version-zh", chinese: true)
  shownVersion = nil
  try window("06-ready-advanced-options", expanded: [.advancedOptions])
  try window("06-ready-advanced-options-zh", chinese: true, expanded: [.advancedOptions])
  model.switchedOnPacks = [biblePack.id]
  try window("06-ready-bible-on", expanded: [.advancedOptions])
  model.switchedOnPacks = []
  model.copyRestrictedPaths = ["Shelf 5/Journal article.pdf", "Shelf 5/A fictional study with a very long title that a narrow row cannot show in full, 1 to 35.pdf"]
  try window("06-ready-copy-restricted")
  try window("06-ready-lists-open", height: 760, expanded: [.copyRestrictedFiles, .unsearchableFiles])
  try window("06-ready-lists-open-zh", chinese: true, height: 760, expanded: [.copyRestrictedFiles, .unsearchableFiles])
  model.copyRestrictedPaths = []
  model.isPaused = true
  try window("07-paused-zh", chinese: true)
  try window("07-paused")
  model.isPaused = false

  model.problem = LibraryError(.folderUnavailable)
  try window("08-problem")
  try window("08-problem-zh", chinese: true)
  model.problem = nil

  try window("09-check-source-empty", section: .checkSource)
  let deltas = sampleHit(
    "A Fictional Study of River Deltas", page: 42,
    text:
      "Sediment builds the delta front each spring. The same pattern returns in later chapters and shapes how the coastline is read.",
    author: "Ines Varga", publisher: "Lagoon University Press", year: "2004", firstPublishedYear: "1961", matchingPages: 178)
  model.sourceSearch.hasSearched = true
  model.sourceSearch.pages = [deltas]
  try window("10-check-source-code", section: .checkSource)

  ShotSettings.checkQuery = "delta front sediment"
  model.sourceSearch.searchedWords = ["delta", "front", "sediment"]
  model.sourceSearch.matchingBooks = 54
  model.sourceSearch.pages = []
  model.sourceSearch.books = [
    deltas,
    sampleHit(
      "Silence and the Novel (edited volume)", page: 17,
      text: "Chapter 3 by Ines Varga. Silence in letters becomes a form of resistance for the narrator.",
      format: "epub", chapter: "Chapter 3: Letters", author: "Mara Inventa; Tomas Fabel", publisher: "Reed & Quill",
      year: "2019", matchingPages: 1),
    sampleHit(
      "Coastal Landforms: An Invented Reader", page: 118,
      text: "Where the delta front meets open water, fine silt settles in layers that record each flood season.",
      author: "Omar Fabricado", matchingPages: 4),
    sampleHit("Delta Front Sediment: A Bibliography", page: 1, text: "", author: "Lena Fictor", matchingPages: 0),
  ]
  try window("11-check-source-books", section: .checkSource, height: 760)
  try window("11-check-source-books-zh", chinese: true, section: .checkSource, height: 760)

  model.sourceSearch.openedBook = deltas
  model.sourceSearch.matchingPages = 178
  model.sourceSearch.pageStep = 5
  model.sourceSearch.pages = [
    deltas,
    sampleHit(
      "A Fictional Study of River Deltas", page: 87,
      text: "By late summer the delta front has moved seaward, and the older sediment sinks under its own weight."),
  ]
  try window("12-check-source-pages", section: .checkSource)
  try window("12-check-source-pages-zh", chinese: true, section: .checkSource)

  model.sourceSearch = SourceSearch()
  model.sourceSearch.hasSearched = true
  model.sourceSearch.partialMatchBooks = 2
  model.sourceSearch.books = [
    sampleHit(
      "Coastal Landforms: An Invented Reader", page: 118,
      text: "Where the delta front meets open water, fine silt settles in layers that record each flood season.",
      matchingPages: 4, missingWord: "sediment"),
    sampleHit(
      "A Fictional Study of River Deltas", page: 87,
      text: "By late summer the older sediment at the front of the shelf sinks under its own weight.",
      matchingPages: 1, missingWord: "delta"),
  ]
  try window("12-check-source-partial", section: .checkSource)
  try window("12-check-source-partial-zh", chinese: true, section: .checkSource)
  model.sourceSearch.matchingBooks = 1
  model.sourceSearch.partialMatchBooks = 1
  model.sourceSearch.books = [deltas, model.sourceSearch.books[0]]
  try window("12-check-source-some-partial", section: .checkSource)
  try window("12-check-source-some-partial-zh", chinese: true, section: .checkSource)
  model.sourceSearch = SourceSearch()
  model.sourceSearch.hasSearched = true
  model.sourceSearch.openedBook = sampleHit("Delta Front Sediment: A Bibliography", page: 1, text: "", author: "Lena Fictor")
  try window("12-check-source-title-only", section: .checkSource)
  model.sourceSearch = SourceSearch()
  model.sourceSearch.hasSearched = true
  try window("13-check-source-nothing", section: .checkSource)
  print("Rendered screens to \(output.path)")
}

/// Clean states for the download page, in both languages, with a fixed clock so reruns match.
@MainActor
func renderSiteScreens(
  model: LibraryModel,
  window: (String, Bool, Section, CGFloat, Set<LibraryPart>) throws -> Void
) throws {
  let morning = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date())!
  for (suffix, chinese) in [("en", false), ("zh", true)] {
    try window("first-run-" + suffix, chinese, .library, 400, [])
  }
  model.folderPath = "/Fictional/Research Library"
  model.totalFiles = 402
  model.searchableFiles = 402
  model.lastScan = morning
  model.indexBytes = 3_800_000
  model.scanStatus = "ready"
  model.connectorCheck = .working
  model.lastToolRequest = morning
  // Researchers type a few words from ChatGPT's answer, so the shot shows a word search.
  ShotSettings.checkQuery = "delta front"
  model.sourceSearch.searchedWords = ["delta", "front"]
  model.sourceSearch.books = [
    sampleHit(
      "A Fictional Study of River Deltas", page: 42,
      text:
        "Sediment builds the delta front each spring. The same pattern returns in later chapters and shapes how the coastline is read.",
      author: "Ines Varga", publisher: "Lagoon University Press", year: "2004", firstPublishedYear: "1961", matchingPages: 23),
    sampleHit(
      "Coastal Landforms: An Invented Reader", page: 118,
      text: "Where the delta front meets open water, fine silt settles in layers that record each flood season.",
      author: "Omar Fabricado", publisher: "Reed & Quill", year: "2019", matchingPages: 4),
    sampleHit(
      "Letters from the Estuary", page: 6,
      text: "She walked out to the delta front at low tide and wrote down the name of every channel.",
      format: "epub", chapter: "Chapter 6", author: "Mara Inventa", year: "1998", matchingPages: 2),
    sampleHit(
      "Rivers, Ports and Imagined Trade", page: 203,
      text: "Merchants moved their warehouses each time the delta front advanced past the old harbour wall.",
      author: "Tomas Fabel", publisher: "Saltmarsh Books", year: "2011", matchingPages: 1),
  ]
  model.sourceSearch.matchingBooks = model.sourceSearch.books.count
  model.sourceSearch.hasSearched = true
  for (suffix, chinese) in [("en", false), ("zh", true)] {
    try window("library-" + suffix, chinese, .library, 400, [])
    try window("connect-" + suffix, chinese, .connect, 790, [])
    try window("check-" + suffix, chinese, .checkSource, 660, [])
  }
}

try await run()
