import CryptoKit
import Foundation

struct ScanProgress: Sendable {
  var isFindingFiles = true
  var checked = 0
  var total = 0
  var parsed = 0
  var needsReading = 0
  /// Files dealt with out of needsReading; moved and unchanged ones need no parsing.
  var handled = 0
  var bytesToRead: Int64 = 0
  var added = 0
  var changed = 0
  var removed = 0
  var currentFile = ""
  var isRecognizing = false
  var pagesToRecognize = 0
  var pagesRecognized = 0
}

/// Thrown before reading starts when the caller declines the estimated work.
struct ReadingNeedsApproval: Error {
  let progress: ScanProgress
}

let awaitingApprovalStatus = "awaiting approval to read"

/// Counts readable documents without touching the index, for a time estimate before a folder is chosen.
func measureDocuments(in folder: URL) -> (count: Int, bytes: Int64, notDownloaded: Int) {
  guard
    let walker = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants])
  else { return (0, 0, 0) }
  var count = 0
  var bytes: Int64 = 0
  var notDownloaded = 0
  for case let url as URL in walker {
    if isNotDownloaded(url) {
      walker.skipDescendants()
      notDownloaded += 1
      continue
    }
    guard DocumentFormat(path: url.path) != nil,
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true
    else { continue }
    count += 1
    bytes += Int64(values.fileSize ?? 0)
  }
  return (count, bytes, notDownloaded)
}

/// Space left for the index on the volume that holds the app's data.
func freeSpaceForIndex() -> Int64? {
  let volume = FileManager.default.homeDirectoryForCurrentUser
  let values = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
  return values?.volumeAvailableCapacityForImportantUsage
}

private let progressInterval: TimeInterval = 0.25

struct ReaderLimits {
  var maxSeconds = 60.0
  /// A batch of page images; the first after installation also waits for macOS to prepare its model.
  var maxRecognitionSeconds = 240.0
  var maxMemoryBytes: UInt64 = 1 << 30
  var maxOutputBytes = 96 << 20

  /// The test override is honored only inside a disposable test profile.
  static let current: ReaderLimits = {
    var limits = ReaderLimits()
    let environment = ProcessInfo.processInfo.environment
    if environment["SR_TEST_HOME"] != nil, let override = environment["SR_TEST_READER_LIMITS"] {
      let values = override.split(separator: ",").compactMap { Double($0) }
      if values.count == 2 {
        limits.maxSeconds = values[0]
        limits.maxRecognitionSeconds = values[0]
        limits.maxMemoryBytes = UInt64(values[1]) << 20
      }
    }
    return limits
  }()
}

enum DiskReserve {
  static let minimumFreeBytes: UInt64 = {
    let environment = ProcessInfo.processInfo.environment
    if environment["SR_TEST_HOME"] != nil,
      let megabytes = environment["SR_TEST_MIN_FREE_MB"].flatMap(UInt64.init)
    {
      return megabytes << 20
    }
    return 1 << 30
  }()

  static var isLow: Bool {
    var volume = statfs()
    guard statfs(Storage.folder.path, &volume) == 0 else { return false }
    return UInt64(volume.f_bavail) * UInt64(volume.f_bsize) < minimumFreeBytes
  }
}

private func memoryFootprint(of processID: pid_t) -> UInt64 {
  var usage = rusage_info_v4()
  let status = withUnsafeMutablePointer(to: &usage) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(processID, RUSAGE_INFO_V4, $0)
    }
  }
  return status == 0 ? usage.ri_phys_footprint : 0
}

private final class ReaderWatchdog: @unchecked Sendable {
  private let lock = NSLock()
  private var firstReason = ""
  var stopReason: String { lock.withLock { firstReason } }

  func kill(_ reader: Process, reason: String) {
    lock.withLock { if firstReason.isEmpty { firstReason = reason } }
    if reader.isRunning { Darwin.kill(reader.processIdentifier, SIGKILL) }
  }
}

func hexString(_ digest: SHA256.Digest) -> String {
  digest.map { String(format: "%02x", $0) }.joined()
}

let maxDocumentBytes: Int64 = 1 << 30

struct OpenedDocument {
  let handle: FileHandle
  let sha256: String
  let byteCount: Int64
}

private func openDocument(_ url: URL) -> OpenedDocument? {
  let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
  guard descriptor >= 0 else { return nil }
  let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  var info = stat()
  guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
  guard info.st_size <= maxDocumentBytes else {
    return OpenedDocument(handle: handle, sha256: "", byteCount: info.st_size)
  }
  var hasher = SHA256()
  var reading = true
  while reading {
    autoreleasepool {
      if let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
      } else {
        reading = false
      }
    }
  }
  guard lseek(descriptor, 0, SEEK_SET) == 0 else { return nil }
  return OpenedDocument(handle: handle, sha256: hexString(hasher.finalize()), byteCount: info.st_size)
}

private func extractText(
  _ document: OpenedDocument, format: DocumentFormat, reader: URL,
  isCancelled: @escaping @Sendable () -> Bool
) -> Extraction {
  guard document.byteCount <= maxDocumentBytes, !document.sha256.isEmpty else {
    return Extraction(warning: "File exceeds 1 GB")
  }
  let output = runReaders(
    [readerProcess(reader, arguments: [format.rawValue], input: document.handle)],
    maxSeconds: ReaderLimits.current.maxSeconds, isCancelled: isCancelled)
  guard let json = output.json else { return Extraction(warning: output.stopReason) }
  return (try? JSONDecoder().decode(Extraction.self, from: json)) ?? Extraction(warning: "Reader stopped")
}

/// One reader draws the pages from the untrusted document; a second recognizes text in the pixels alone.
private func recognizePages(
  _ pages: [Int], of document: OpenedDocument, reader: URL,
  isCancelled: @escaping @Sendable () -> Bool
) -> Recognition {
  let pixels = Pipe()
  let renderer = readerProcess(
    reader,
    arguments: [renderCommand, pages.map(String.init).joined(separator: ",")],
    input: document.handle)
  renderer.standardOutput = pixels
  let recognizer = readerProcess(reader, arguments: [recognizeCommand], input: pixels)
  let output = runReaders(
    [renderer, recognizer], maxSeconds: ReaderLimits.current.maxRecognitionSeconds, isCancelled: isCancelled)
  guard let json = output.json else { return Recognition(warning: output.stopReason) }
  return (try? JSONDecoder().decode(Recognition.self, from: json)) ?? Recognition(warning: "Reader stopped")
}

private func readerProcess(_ reader: URL, arguments: [String], input: Any) -> Process {
  let process = Process()
  process.executableURL = reader
  process.arguments = arguments
  process.standardInput = input
  process.standardError = FileHandle.nullDevice
  process.qualityOfService = .utility
  return process
}

/// The last reader's JSON, or why the readers were stopped. Every reader must finish cleanly.
/// Cancelling stops them at once; the caller discards the result.
private func runReaders(
  _ readers: [Process], maxSeconds: Double, isCancelled: @escaping @Sendable () -> Bool
) -> (json: Data?, stopReason: String) {
  let output = Pipe()
  readers.last?.standardOutput = output
  let limits = ReaderLimits.current
  let watchdog = ReaderWatchdog()
  defer { for reader in readers where reader.isRunning { watchdog.kill(reader, reason: "Reader stopped") } }
  do {
    for reader in readers { try reader.run() }
    let processIDs = readers.map(\.processIdentifier)
    let started = Date()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
    timer.setEventHandler {
      if isCancelled() {
        for reader in readers { watchdog.kill(reader, reason: "Reading paused") }
      } else if Date().timeIntervalSince(started) > maxSeconds {
        for reader in readers { watchdog.kill(reader, reason: "Reader timed out") }
      } else if processIDs.contains(where: { memoryFootprint(of: $0) > limits.maxMemoryBytes }) {
        for reader in readers { watchdog.kill(reader, reason: "File needs too much memory") }
      }
    }
    timer.resume()
    defer { timer.cancel() }
    var json = Data()
    while let chunk = try output.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
      json.append(chunk)
      if json.count > limits.maxOutputBytes {
        for reader in readers { watchdog.kill(reader, reason: "Reader output too large") }
        break
      }
    }
    for reader in readers { reader.waitUntilExit() }
    if !watchdog.stopReason.isEmpty { return (nil, watchdog.stopReason) }
    if readers.allSatisfy({ $0.terminationStatus == 0 && $0.terminationReason == .exit }) { return (json, "") }
  } catch {
    return (nil, watchdog.stopReason.isEmpty ? "Could not run reader" : watchdog.stopReason)
  }
  return (nil, "Reader stopped")
}

struct IndexedDocument {
  let path: String
  let sourceID: String
  let fileIdentity: String
  let title: String
  let pageCount: Int
  let sha256: String
  let author: String

  static let columns = "path,source_id,file_identity,title,page_count,sha256,author"

  init(_ row: Store.Row) {
    path = row[0]
    sourceID = row[1]
    fileIdentity = row[2]
    title = row[3]
    pageCount = Int(row[4]) ?? 0
    sha256 = row[5]
    author = row[6]
  }
}

func newSourceID() -> String {
  String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
}

private let documentColumns =
  "source_id,path,file_identity,title,page_count,warning,sha256,title_keywords,author,attribution,copying_restricted"
private let publicationColumns = "publisher,published_year,first_published_year"
private let documentInsert = "INSERT INTO documents(\(documentColumns)) VALUES(?,?,?,?,?,?,?,?,?,?,CAST(? AS INTEGER))"
private let publishedDocumentInsert =
  "INSERT INTO documents(\(documentColumns),\(publicationColumns)) VALUES(?,?,?,?,?,?,?,?,?,?,CAST(? AS INTEGER),?,?,?)"

extension Store {
  func scan(
    reader: URL, retryFailed: Bool = false, isCancelled: @escaping @Sendable () -> Bool = { false },
    approveReading: (ScanProgress) -> Bool = { _ in true },
    report: (ScanProgress) -> Void = { _ in }
  ) throws -> ScanProgress {
    try Storage.createPrivateFolder()
    guard let lock = IndexLock(waitingUpTo: 2) else { throw ScanAlreadyRunning() }
    defer { withExtendedLifetime(lock) {} }
    let folder = try selectedFolder()
    try setValue("scanning", for: "status")
    var finished = false
    defer { if !finished { try? setValue("interrupted", for: "status") } }
    var someFoldersUnreadable = false
    var someFoldersNotDownloaded = false
    // What these hold is unknown, so their files keep the text already read.
    var unavailablePaths = [String]()
    func relativePath(_ url: URL) -> String { String(url.path.dropFirst(folder.path.count + 1)) }
    guard
      let walker = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { url, _ in
          someFoldersUnreadable = true
          unavailablePaths.append(relativePath(url))
          return true
        })
    else { throw LibraryError(.folderUnavailable, detail: "enumerator could not open folder") }
    var documents = [String: URL]()
    var unreadableFormats = [String: (url: URL, warning: String)]()
    var progress = ScanProgress()
    report(progress)
    for case let url as URL in walker {
      if isCancelled() { throw CancellationError() }
      var info = stat()
      guard lstat(url.path, &info) == 0 else {
        someFoldersUnreadable = true
        unavailablePaths.append(relativePath(url))
        continue
      }
      let kind = info.st_mode & S_IFMT
      if kind == S_IFDIR && info.st_flags & datalessFlag != 0 {
        walker.skipDescendants()
        someFoldersNotDownloaded = true
        unavailablePaths.append(relativePath(url))
        continue
      }
      guard kind == S_IFREG, url.path.hasPrefix(folder.path + "/") else { continue }
      let path = relativePath(url)
      if let warning = unreadableFormatWarnings[url.pathExtension.lowercased()] {
        unreadableFormats[path] = (url, warning)
        continue
      }
      guard DocumentFormat(path: path) != nil else { continue }
      documents[path] = url
      if documents.count % 200 == 0 {
        progress.total = documents.count
        report(progress)
      }
    }
    _ = try selectedFolder()

    let indexed = try run("SELECT \(IndexedDocument.columns) FROM documents").map(
      IndexedDocument.init)
    let indexedByPath = Dictionary(uniqueKeysWithValues: indexed.map { ($0.path, $0) })
    // Removed files stay until the scan ends so a moved file keeps its source ID.
    var removedBySHA256 = [String: IndexedDocument]()
    let knownPaths = Set(documents.keys).union(unreadableFormats.keys)
    let missing = indexed.filter { document in
      !knownPaths.contains(document.path)
        && !unavailablePaths.contains { $0.isEmpty || document.path == $0 || document.path.hasPrefix($0 + "/") }
    }
    /// A file that cannot be opened for now, such as one moved to online storage, keeps its text.
    func keepsText(_ previous: IndexedDocument?, at url: URL) -> Bool {
      (previous?.pageCount ?? 0) > 0 && fileIdentity(url) == nil
    }
    try transaction {
      for (path, file) in unreadableFormats {
        let identity = fileIdentity(file.url) ?? ""
        let previous = indexedByPath[path]
        guard previous?.fileIdentity != identity else { continue }
        if let previous { try removeDocument(previous.sourceID) }
        let filename = file.url.deletingPathExtension().lastPathComponent
        try run(
          documentInsert,
          [newSourceID(), path, identity, filename, "0", file.warning, "", filename, "",
           foldedForMatching(filename), "0"])
      }
      for document in missing {
        if document.sha256.isEmpty || document.pageCount == 0
          || removedBySHA256[document.sha256] != nil
        {
          try removeDocument(document.sourceID)
        } else {
          removedBySHA256[document.sha256] = document
        }
      }
    }

    progress.isFindingFiles = false
    progress.total = documents.count
    progress.removed = missing.count
    for (path, url) in documents {
      let previous = indexedByPath[path]
      if keepsText(previous, at: url) { continue }
      let isChanged = previous != nil && previous?.fileIdentity != (fileIdentity(url) ?? "")
      guard previous == nil || isChanged || (retryFailed && previous?.pageCount == 0) else { continue }
      if previous == nil { progress.added += 1 } else if isChanged { progress.changed += 1 }
      progress.needsReading += 1
      progress.bytesToRead += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    report(progress)
    guard approveReading(progress) else {
      try setValue(awaitingApprovalStatus, for: "status")
      finished = true
      throw ReadingNeedsApproval(progress: progress)
    }
    var lastReport = Date()
    for path in documents.keys.sorted() {
      if isCancelled() { throw CancellationError() }
      if DiskReserve.isLow {
        try setValue("low disk space", for: "status")
        finished = true
        throw LibraryError(.diskAlmostFull)
      }
      defer {
        progress.checked += 1
        if progress.checked == progress.total || Date().timeIntervalSince(lastReport) > progressInterval {
          report(progress)
          lastReport = Date()
        }
      }
      guard let url = documents[path], let format = DocumentFormat(path: path) else { continue }
      let previous = indexedByPath[path]
      if keepsText(previous, at: url) {
        if isNotDownloaded(url) { someFoldersNotDownloaded = true } else { someFoldersUnreadable = true }
        continue
      }
      let identity = fileIdentity(url) ?? ""
      let needsRetry = retryFailed && previous?.pageCount == 0
      guard identity != previous?.fileIdentity || needsRetry else { continue }
      defer { progress.handled += 1 }
      let filename = url.deletingPathExtension().lastPathComponent
      let sourceID =
        previous?.fileIdentity == identity ? previous?.sourceID ?? newSourceID() : newSourceID()

      guard
        let file = try? verifiedFile(in: folder, relativePath: path, expectedIdentity: identity),
        let opened = openDocument(file)
      else {
        try transaction {
          if let previous { try removeDocument(previous.sourceID) }
          try run(
            documentInsert,
            [sourceID, path, identity, filename, "0",
             isNotDownloaded(url) ? notDownloadedWarning : unreadableWarning, "", filename, "",
             foldedForMatching(filename), "0"])
        }
        continue
      }

      if let previous, !opened.sha256.isEmpty, previous.sha256 == opened.sha256, previous.pageCount > 0 {
        try run(
          "UPDATE documents SET file_identity=? WHERE source_id=?", [identity, previous.sourceID])
        progress.changed -= 1
        continue
      }

      if !opened.sha256.isEmpty, let moved = removedBySHA256.removeValue(forKey: opened.sha256) {
        try transaction {
          if let previous { try removeDocument(previous.sourceID) }
          let keywords = titleKeywords(filename: filename, title: moved.title, author: moved.author)
          try run(
            """
            UPDATE documents SET path=?, file_identity=?, title_keywords=?, attribution=?
            WHERE source_id=?
            """, [path, identity, keywords, foldedForMatching(keywords), moved.sourceID])
          try refreshTitleKeywords(ofDocument: moved.sourceID)
        }
        if previous == nil { progress.added -= 1 }
        progress.removed -= 1
        continue
      }

      if !opened.sha256.isEmpty,
        let identical = try run(
          "SELECT \(IndexedDocument.columns) FROM documents WHERE sha256=? AND page_count>0 AND path!=? LIMIT 1",
          [opened.sha256, path]
        ).first.map(IndexedDocument.init)
      {
        try transaction {
          if let previous { try removeDocument(previous.sourceID) }
          try addCopy(
            of: identical, sourceID: sourceID, path: path, identity: identity,
            keywords: titleKeywords(
              filename: filename, title: identical.title, author: identical.author))
        }
        continue
      }

      progress.currentFile = url.lastPathComponent
      report(progress)
      let extraction = extractText(
        opened, format: format, reader: reader,
        isCancelled: isCancelled)
      progress.parsed += 1
      if isCancelled() { throw CancellationError() }
      let readerSawHashedBytes = extraction.sha256.isEmpty || extraction.sha256 == opened.sha256
      guard (fileIdentity(url) ?? "") == identity, readerSawHashedBytes else {
        someFoldersUnreadable = true
        continue
      }
      if identity == previous?.fileIdentity && !extraction.pages.isEmpty { progress.changed += 1 }
      let embeddedTitle = cleanedTitle(extraction.embeddedTitle)
      let title = embeddedTitle.isEmpty ? filename : embeddedTitle
      let publication = extraction.publicationDetails
      let author = publication.author
      let keywords = titleKeywords(filename: filename, title: title, author: author)
      let warning = extraction.pagesToRecognize.isEmpty ? extraction.warning : awaitingRecognitionWarning
      try transaction {
        if let previous { try removeDocument(previous.sourceID) }
        try run(
          publishedDocumentInsert,
          [
            sourceID, path, identity, title, String(extraction.pages.count), warning,
            extraction.sha256.isEmpty ? "" : opened.sha256, keywords, author, foldedForMatching(keywords),
            extraction.isCopyRestricted ? "1" : "0", publication.publisher, publication.year,
            publication.firstPublishedYear,
          ])
        try addPages(extraction.pages, labels: extraction.pageLabels, to: sourceID, keywords: keywords)
        try updateRunningHeads(of: sourceID)
        for page in extraction.pagesToRecognize where (1...extraction.pages.count).contains(page) {
          let label = page <= extraction.pageLabels.count ? extraction.pageLabels[page - 1] : ""
          try run(
            "INSERT OR IGNORE INTO pages_to_recognize VALUES(?,CAST(? AS INTEGER),?)", [sourceID, String(page), label])
        }
      }
    }
    try transaction {
      for document in removedBySHA256.values { try removeDocument(document.sourceID) }
    }
    _ = try selectedFolder()
    try setValue(ISO8601DateFormatter().string(from: Date()), for: "lastScan")

    // Pages read from their image are approved on their own, so they never hold back new files.
    let waitingPages = try pagesWaitingForRecognition()
    if waitingPages > 0 {
      var request = progress
      request.needsReading = 0
      request.bytesToRead = 0
      request.pagesToRecognize = waitingPages
      guard approveReading(request) else {
        try setValue(awaitingApprovalStatus, for: "status")
        finished = true
        throw ReadingNeedsApproval(progress: request)
      }
    }
    // After a pause the count keeps the pages already read, so it does not look like starting over.
    let pagesReadEarlier = waitingPages > 0 ? Int(try value(for: pagesReadEarlierKey)) ?? 0 : 0
    progress.pagesRecognized = pagesReadEarlier
    progress.pagesToRecognize = pagesReadEarlier + waitingPages
    if waitingPages > 0 {
      try recognizeWaitingPages(in: folder, reader: reader, progress: &progress, isCancelled: isCancelled, report: report)
    }
    let status =
      someFoldersNotDownloaded ? notDownloadedStatus : someFoldersUnreadable ? "some folders unavailable" : "ready"
    try setValue(status, for: "status")
    finished = true
    return progress
  }

  /// Caller holds a transaction.
  private func addPages(_ pages: [String], labels: [String], to sourceID: String, keywords: String) throws {
    var reusedTextIDs = Set<String>()
    let packs = try enabledSubjectPacks()
    for (index, text) in pages.enumerated() where !text.isEmpty {
      let stored = try storedText(text, keywords: keywords, packs: packs)
      if stored.isShared { reusedTextIDs.insert(stored.id) }
      try addPage(index + 1, textID: stored.id, label: index < labels.count ? labels[index] : "", to: sourceID)
    }
    for textID in reusedTextIDs { try refreshTitleKeywords(ofText: textID) }
  }

  /// Caller holds a transaction. Identical page texts are stored and searched once.
  private func storedText(_ text: String, keywords: String, packs: [SubjectPack]) throws -> (id: String, isShared: Bool) {
    let textHash = hexString(SHA256.hash(data: Data(text.utf8)))
    if let existing = try run("SELECT id FROM page_texts WHERE sha256=?", [textHash]).first?.first {
      return (existing, true)
    }
    try run(
      "INSERT INTO page_texts(sha256,use_count,is_reference_list) VALUES(?,0,CAST(? AS INTEGER))",
      [textHash, isReferenceListOrIndex(text) ? "1" : "0"])
    let created = String(lastInsertedRowID)
    try run(
      """
      INSERT INTO text_search(rowid,body,title_keywords,folded_body,folded_title,rejoined)
      VALUES(CAST(? AS INTEGER),?,?,?,?,?)
      """, [created, text, keywords, foldedIfNeeded(text), foldedIfNeeded(keywords), rejoinedWords(in: text)])
    try addStems(ofText: created)
    try addSubjectCitations(in: text, textID: created, packs: packs)
    return (created, false)
  }

  /// Caller holds a transaction.
  private func addPage(_ page: Int, textID: String, label: String, to sourceID: String, recognized: Bool = false) throws {
    try run(
      "INSERT INTO document_pages VALUES(?,CAST(? AS INTEGER),CAST(? AS INTEGER),?,CAST(? AS INTEGER))",
      [sourceID, String(page), textID, label, recognized ? "1" : "0"])
    try run("UPDATE page_texts SET use_count=use_count+1 WHERE id=CAST(? AS INTEGER)", [textID])
  }

  /// Pages waiting across the library, counting identical files once.
  func pagesWaitingForRecognition() throws -> Int {
    Int(
      try run(
        """
        SELECT count(*) FROM (SELECT DISTINCT d.sha256, r.page FROM pages_to_recognize r
          JOIN documents d ON d.source_id=r.source_id)
        """
      ).first?.first ?? "") ?? 0
  }

  /// Reads waiting pages from their images in small batches, so quitting loses at most one batch.
  /// macOS can fail to recognize text for a while, so pages that fail are not taken for pages without text.
  private func recognizeWaitingPages(
    in folder: URL, reader: URL, progress: inout ScanProgress, isCancelled: @escaping @Sendable () -> Bool,
    report: (ScanProgress) -> Void
  ) throws {
    typealias PagesOfFile = (sha256: String, copies: [Row], pages: [Int])
    progress.isRecognizing = true
    report(progress)

    /// Holds only the pages that worked; nil when no copy of the file can be opened.
    func recognizedText(of pages: [Int], in file: PagesOfFile) throws -> [Int: String]? {
      if isCancelled() { throw CancellationError() }
      if DiskReserve.isLow {
        try setValue("low disk space", for: "status")
        throw LibraryError(.diskAlmostFull)
      }
      let readable = file.copies.lazy.compactMap { copy -> (path: String, opened: OpenedDocument)? in
        guard let url = try? verifiedFile(in: folder, relativePath: copy[0], expectedIdentity: copy[1]),
          let opened = openDocument(url), opened.sha256 == file.sha256
        else { return nil }
        return (copy[0], opened)
      }.first
      guard let readable else { return nil }
      progress.currentFile = URL(fileURLWithPath: readable.path).lastPathComponent
      report(progress)
      let recognition = recognizePages(pages, of: readable.opened, reader: reader, isCancelled: isCancelled)
      if isCancelled() { throw CancellationError() }
      guard recognition.sha256 == file.sha256 else { return [:] }
      return Dictionary(recognition.pages.map { ($0.page, $0.text) }, uniquingKeysWith: { first, _ in first })
        .filter { pages.contains($0.key) }
    }
    func store(_ textByPage: [Int: String], of file: PagesOfFile) throws {
      guard !textByPage.isEmpty else { return }
      try transaction {
        let packs = try enabledSubjectPacks()
        for (page, text) in textByPage.sorted(by: { $0.key < $1.key }) {
          for copy in file.copies { try storeRecognizedText(text, page: page, sourceID: copy[2], packs: packs) }
        }
        try setValue(String(progress.pagesRecognized + textByPage.count), for: pagesReadEarlierKey)
      }
      progress.pagesRecognized += textByPage.count
      report(progress)
    }
    func updateFile(_ file: PagesOfFile) throws {
      try transaction {
        for copy in file.copies {
          try updateRunningHeads(of: copy[2])
          try updatePublicationDetails(of: copy[2])
        }
      }
      try run(
        """
        UPDATE documents SET warning=CASE
            WHEN EXISTS(SELECT 1 FROM pages_to_recognize r WHERE r.source_id=documents.source_id) THEN ?1
            WHEN NOT EXISTS(SELECT 1 FROM document_pages p WHERE p.source_id=documents.source_id) THEN ?2
            ELSE '' END
        WHERE sha256=?3 AND warning IN (?1, ?2, '')
        """, [awaitingRecognitionWarning, noTextWarning, file.sha256])
    }

    let files = try run(
      """
      SELECT d.sha256, group_concat(DISTINCT r.page) FROM pages_to_recognize r
      JOIN documents d ON d.source_id=r.source_id GROUP BY d.sha256 ORDER BY min(d.path)
      """
    ).map { row -> PagesOfFile in
      (
        sha256: row[0],
        copies: try run("SELECT path, file_identity, source_id FROM documents WHERE sha256=? ORDER BY path", [row[0]]),
        pages: Set(row[1].split(separator: ",").compactMap { Int($0) }).sorted()
      )
    }
    var failed = [PagesOfFile]()
    var recognitionWorks = false
    everyFile: for file in files {
      for start in stride(from: 0, to: file.pages.count, by: maxPagesPerRecognition) {
        let batch = Array(file.pages[start..<min(start + maxPagesPerRecognition, file.pages.count)])
        // An unreadable file keeps its pages waiting for the next check.
        guard let textByPage = try recognizedText(of: batch, in: file) else { break }
        try store(textByPage, of: file)
        if !textByPage.isEmpty { recognitionWorks = true }
        let missing = batch.filter { textByPage[$0] == nil }
        if !missing.isEmpty { failed.append((file.sha256, file.copies, missing)) }
        // Two failures and no success point to macOS rather than to a page.
        if !recognitionWorks && failed.count == 2 { break everyFile }
      }
      try updateFile(file)
    }
    var failedRounds = 0
    if !recognitionWorks && !failed.isEmpty { failedRounds = (Int(try value(for: failedRecognitionRoundsKey)) ?? 0) + 1 }
    if recognitionWorks || failedRounds == maxFailedRecognitionRounds {
      failedRounds = 0
      // One page at a time, so a page that can never be read costs no other page.
      for file in failed {
        for page in file.pages {
          guard let textByPage = try recognizedText(of: [page], in: file) else { break }
          try store([page: textByPage[page] ?? ""], of: file)
        }
        try updateFile(file)
      }
    }
    try setValue(String(failedRounds), for: failedRecognitionRoundsKey)
    try setValue("0", for: pagesReadEarlierKey)
    progress.isRecognizing = false
    progress.currentFile = ""
  }

  /// Caller holds a transaction. A page with its own text only gets misread letters corrected;
  /// a page without is replaced when the recognized text says more.
  private func storeRecognizedText(_ text: String, page: Int, sourceID: String, packs: [SubjectPack]) throws {
    guard
      let label = try run(
        "DELETE FROM pages_to_recognize WHERE source_id=? AND page=CAST(? AS INTEGER) RETURNING page_label",
        [sourceID, String(page)]
      ).first?.first
    else { return }
    let existing = try run(
      """
      SELECT p.text_id, t.body FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
      WHERE p.source_id=? AND p.page=CAST(? AS INTEGER)
      """, [sourceID, String(page)]
    ).first
    let ownText = existing?[1] ?? ""
    let replacement: String
    if usefulCharacterCount(ownText) >= minimumPageCharacters {
      replacement = correctingLetterPairs(in: ownText, recognizedText: text)
      guard replacement != ownText else { return }
    } else {
      guard usefulCharacterCount(text) > usefulCharacterCount(ownText) else { return }
      replacement = text
    }
    if let existing {
      try run("DELETE FROM document_pages WHERE source_id=? AND page=CAST(? AS INTEGER)", [sourceID, String(page)])
      try releaseText(existing[0])
    }
    let keywords = try run("SELECT title_keywords FROM documents WHERE source_id=?", [sourceID]).first?.first ?? ""
    let stored = try storedText(replacement, keywords: keywords, packs: packs)
    try addPage(page, textID: stored.id, label: label, to: sourceID, recognized: true)
    if stored.isShared { try refreshTitleKeywords(ofText: stored.id) }
  }

  /// Caller holds a transaction. Identical bytes share every page text without parsing.
  private func addCopy(
    of original: IndexedDocument, sourceID: String, path: String, identity: String,
    keywords: String
  ) throws {
    let details = try run(
      "SELECT page_count,warning,copying_restricted,\(publicationColumns) FROM documents WHERE source_id=?",
      [original.sourceID])[0]
    try run(
      publishedDocumentInsert,
      [sourceID, path, identity, original.title, details[0], details[1], original.sha256, keywords,
       original.author, foldedForMatching(keywords)] + details[2...])
    try run(
      "INSERT INTO document_pages SELECT ?, page, text_id, page_label, recognized FROM document_pages WHERE source_id=?",
      [sourceID, original.sourceID])
    try run(
      "INSERT INTO pages_to_recognize SELECT ?, page, page_label FROM pages_to_recognize WHERE source_id=?",
      [sourceID, original.sourceID])
    try run(
      """
      UPDATE page_texts SET use_count=(SELECT count(*) FROM document_pages WHERE text_id=page_texts.id)
      WHERE id IN (SELECT text_id FROM document_pages WHERE source_id=?)
      """, [sourceID])
    try refreshTitleKeywords(ofDocument: sourceID)
    try updateRunningHeads(of: sourceID)
  }
}
