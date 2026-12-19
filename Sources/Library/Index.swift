import CryptoKit
import Foundation

struct ScanProgress: Sendable {
  var isFindingFiles = true
  var checked = 0
  var total = 0
  var parsed = 0
  var needsReading = 0
  var bytesToRead: Int64 = 0
  var added = 0
  var changed = 0
  var removed = 0
  var currentFile = ""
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

let maxDocumentBytes: Int64 = 256 << 20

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

private func extractText(_ document: OpenedDocument, format: DocumentFormat, reader: URL) -> Extraction {
  guard document.byteCount <= maxDocumentBytes, !document.sha256.isEmpty else {
    return Extraction(warning: "File exceeds 256 MB")
  }
  let process = Process()
  process.executableURL = reader
  process.arguments = [format.rawValue]
  process.standardInput = document.handle
  process.standardError = FileHandle.nullDevice
  process.qualityOfService = .utility
  let output = Pipe()
  process.standardOutput = output
  let limits = ReaderLimits.current
  let watchdog = ReaderWatchdog()
  do {
    try process.run()
    let processID = process.processIdentifier
    let started = Date()
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
    timer.setEventHandler {
      if Date().timeIntervalSince(started) > limits.maxSeconds {
        watchdog.kill(process, reason: "Reader timed out")
      } else if memoryFootprint(of: processID) > limits.maxMemoryBytes {
        watchdog.kill(process, reason: "File needs too much memory")
      }
    }
    timer.resume()
    defer { timer.cancel() }
    var json = Data()
    while let chunk = try output.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
      json.append(chunk)
      if json.count > limits.maxOutputBytes {
        watchdog.kill(process, reason: "Reader output too large")
        break
      }
    }
    process.waitUntilExit()
    if !watchdog.stopReason.isEmpty { return Extraction(warning: watchdog.stopReason) }
    if process.terminationStatus == 0, process.terminationReason == .exit {
      return try JSONDecoder().decode(Extraction.self, from: json)
    }
  } catch {
    return Extraction(
      warning: watchdog.stopReason.isEmpty ? "Could not run reader" : watchdog.stopReason)
  }
  return Extraction(warning: "Reader stopped")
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

func titleKeywords(filename: String, title: String, author: String) -> String {
  ([filename] + [title, author].filter { !$0.isEmpty && $0 != filename }).joined(separator: " ")
}

private let documentColumns =
  "source_id,path,file_identity,title,page_count,warning,sha256,title_keywords,author,attribution"
private let documentInsert = "INSERT INTO documents(\(documentColumns)) VALUES(?,?,?,?,?,?,?,?,?,?)"

extension Store {
  func scan(
    reader: URL, retryFailed: Bool = false, isCancelled: () -> Bool = { false },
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
    guard
      let walker = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, _ in
          someFoldersUnreadable = true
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
        continue
      }
      let kind = info.st_mode & S_IFMT
      if kind == S_IFDIR && info.st_flags & datalessFlag != 0 {
        walker.skipDescendants()
        someFoldersNotDownloaded = true
        continue
      }
      guard kind == S_IFREG, url.path.hasPrefix(folder.path + "/") else { continue }
      let path = String(url.path.dropFirst(folder.path.count + 1))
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
           foldedForMatching(filename)])
      }
      for document in indexed where !knownPaths.contains(document.path) {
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
    progress.removed = indexed.filter { !knownPaths.contains($0.path) }.count
    for (path, url) in documents {
      let previous = indexedByPath[path]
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
      let identity = fileIdentity(url) ?? ""
      let needsRetry = retryFailed && previous?.pageCount == 0
      guard identity != previous?.fileIdentity || needsRetry else { continue }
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
             foldedForMatching(filename)])
        }
        continue
      }

      if let previous, !opened.sha256.isEmpty, previous.sha256 == opened.sha256, previous.pageCount > 0 {
        try run(
          "UPDATE documents SET file_identity=? WHERE source_id=?", [identity, previous.sourceID])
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
      let extraction = extractText(opened, format: format, reader: reader)
      progress.parsed += 1
      if isCancelled() { throw CancellationError() }
      let readerSawHashedBytes = extraction.sha256.isEmpty || extraction.sha256 == opened.sha256
      guard (fileIdentity(url) ?? "") == identity, readerSawHashedBytes else {
        someFoldersUnreadable = true
        continue
      }
      let title = extraction.embeddedTitle.isEmpty ? filename : extraction.embeddedTitle
      let author = extraction.embeddedAuthor
      let keywords = titleKeywords(filename: filename, title: title, author: author)
      try transaction {
        if let previous { try removeDocument(previous.sourceID) }
        try run(
          documentInsert,
          [
            sourceID, path, identity, title, String(extraction.pages.count), extraction.warning,
            extraction.sha256.isEmpty ? "" : opened.sha256, keywords, author, foldedForMatching(keywords),
          ])
        try addPages(extraction.pages, labels: extraction.pageLabels, to: sourceID, keywords: keywords)
      }
    }
    try transaction {
      for document in removedBySHA256.values { try removeDocument(document.sourceID) }
    }
    _ = try selectedFolder()
    try setValue(ISO8601DateFormatter().string(from: Date()), for: "lastScan")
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
      let textHash = hexString(SHA256.hash(data: Data(text.utf8)))
      var textID = try run("SELECT id FROM page_texts WHERE sha256=?", [textHash]).first?.first
      if let existing = textID {
        reusedTextIDs.insert(existing)
      } else {
        try run("INSERT INTO page_texts(sha256,use_count) VALUES(?,0)", [textHash])
        let created = String(lastInsertedRowID)
        try run(
          """
          INSERT INTO text_search(rowid,body,title_keywords,folded_body,folded_title)
          VALUES(CAST(? AS INTEGER),?,?,?,?)
          """, [created, text, keywords, foldedIfNeeded(text), foldedIfNeeded(keywords)])
        try addSubjectCitations(in: text, textID: created, packs: packs)
        textID = created
      }
      try run(
        "INSERT INTO document_pages VALUES(?,CAST(? AS INTEGER),CAST(? AS INTEGER),?)",
        [sourceID, String(index + 1), textID!, index < labels.count ? labels[index] : ""])
      try run("UPDATE page_texts SET use_count=use_count+1 WHERE id=CAST(? AS INTEGER)", [textID!])
    }
    for textID in reusedTextIDs { try refreshTitleKeywords(ofText: textID) }
  }

  /// Caller holds a transaction. Identical bytes share every page text without parsing.
  private func addCopy(
    of original: IndexedDocument, sourceID: String, path: String, identity: String,
    keywords: String
  ) throws {
    let details = try run(
      "SELECT page_count, warning FROM documents WHERE source_id=?", [original.sourceID])[0]
    try run(
      documentInsert,
      [sourceID, path, identity, original.title, details[0], details[1], original.sha256, keywords,
       original.author, foldedForMatching(keywords)])
    try run(
      "INSERT INTO document_pages SELECT ?, page, text_id, page_label FROM document_pages WHERE source_id=?",
      [sourceID, original.sourceID])
    try run(
      """
      UPDATE page_texts SET use_count=(SELECT count(*) FROM document_pages WHERE text_id=page_texts.id)
      WHERE id IN (SELECT text_id FROM document_pages WHERE source_id=?)
      """, [sourceID])
    try refreshTitleKeywords(ofDocument: sourceID)
  }

  private func refreshTitleKeywords(ofDocument sourceID: String) throws {
    for row in try run(
      "SELECT DISTINCT text_id FROM document_pages WHERE source_id=?", [sourceID])
    {
      try refreshTitleKeywords(ofText: row[0])
    }
  }
}
