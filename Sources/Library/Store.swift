import Foundation
import SQLite3

typealias JSONObject = [String: Any]

struct ScanAlreadyRunning: Error {}

enum Storage {
  static let folder: URL = {
    if let testHome = ProcessInfo.processInfo.environment["SR_TEST_HOME"], testHome.hasPrefix("/") {
      return URL(fileURLWithPath: testHome, isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Smart Researcher", isDirectory: true)
  }()
  static let indexFile = folder.appendingPathComponent("library.sqlite")
  static let lastLookupFile = folder.appendingPathComponent("last-lookup")
  static let savedFolderFile = folder.appendingPathComponent("settings.json")
  static let lockFile = folder.appendingPathComponent("index.lock")

  static func createPrivateFolder() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // The folder may predate this version with wider permissions.
    guard chmod(folder.path, 0o700) == 0 else {
      throw LibraryError(.cannotProtectData, detail: "chmod errno \(errno)")
    }
  }

  static func restrictFilePermissions() {
    for name in [
      "library.sqlite", "library.sqlite-wal", "library.sqlite-shm", "settings.json", "index.lock",
      "last-lookup",
    ] {
      chmod(folder.appendingPathComponent(name).path, 0o600)
    }
  }
}

struct SavedFolder: Codable {
  var path: String
  var identity: String

  static func load() -> SavedFolder? {
    guard let data = try? Data(contentsOf: Storage.savedFolderFile) else { return nil }
    return try? JSONDecoder().decode(SavedFolder.self, from: data)
  }

  func save() throws {
    try JSONEncoder().encode(self).write(to: Storage.savedFolderFile, options: [.atomic])
    Storage.restrictFilePermissions()
  }

  static func clear() {
    try? FileManager.default.removeItem(at: Storage.savedFolderFile)
  }
}

/// Single index writer across processes. Closing the descriptor releases the lock.
final class IndexLock {
  private let descriptor: Int32

  init?(waitingUpTo seconds: Double) {
    descriptor = open(Storage.lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { return nil }
    let deadline = Date().addingTimeInterval(seconds)
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard Date() < deadline else {
        close(descriptor)
        return nil
      }
      usleep(50_000)
    }
  }
  deinit { close(descriptor) }

  static var isHeld: Bool {
    let probe = open(Storage.lockFile.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard probe >= 0 else { return false }
    defer { close(probe) }
    return flock(probe, LOCK_SH | LOCK_NB) != 0
  }
}

/// Comma-separated optional subject packs that are switched on.
let switchedOnPacksKey = "subject_packs"

final class Store {
  typealias Row = [String]
  static let schemaVersion = 15
  /// Any part of a larger index beyond this is read without a mapping.
  private static let mappedIndexBytes = 1 << 30

  private let connection: OpaquePointer
  private(set) var hasOutdatedSchema = false
  private(set) var lastInsertedRowID: Int64 = 0

  private var lastError: LibraryError {
    LibraryError(
      .databaseFailed, detail: "SQLite: " + String(cString: sqlite3_errmsg(connection)),
      sqliteCode: sqlite3_errcode(connection))
  }

  init(writable: Bool = false) throws {
    if writable { try Storage.createPrivateFolder() }
    var opened: OpaquePointer?
    let flags = writable ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
    guard sqlite3_open_v2(Storage.indexFile.path, &opened, flags, nil) == SQLITE_OK, let opened
    else {
      sqlite3_close(opened)
      throw LibraryError(.cannotOpenIndex)
    }
    connection = opened
    sqlite3_busy_timeout(connection, 3000)
    // Without a mapping, macOS's SQLite releases and reclaims its page cache for every page a search scores.
    if !writable { try run("PRAGMA mmap_size=\(Store.mappedIndexBytes)") }
    addTextFunction("folded_for_matching", foldedForMatching)
    addTextFunction("rejoined_words", rejoinedWords)
    addTextFunction("useful_character_count") { String(usefulCharacterCount($0)) }
    addTextFunction("is_reference_list_or_index") { isReferenceListOrIndex($0) ? "1" : "0" }
    let version = Int(try run("PRAGMA user_version").first?.first ?? "") ?? 0
    let tableCount = try run("SELECT count(*) FROM sqlite_master").first?.first ?? "0"
    hasOutdatedSchema = version != Store.schemaVersion && tableCount != "0"
    if !writable && hasOutdatedSchema {
      throw LibraryError(.updateUnfinished)
    }
    if writable {
      try run("PRAGMA journal_mode=WAL")
      try run("PRAGMA secure_delete=ON")
      if hasOutdatedSchema && (6...14).contains(version) {
        if version == 6 { try addPageRecognition() }
        if version <= 7 { try queueMisreadLetterPairs() }
        if version <= 8 { try addRunningHeads() }
        if version <= 9 { try rereadLargeFiles() }
        if version <= 10 { try separateCopyRestrictedPDFs() }
        if version <= 11 { try rereadCopyRestrictedPDFs() }
        if version <= 12 { try rebuildTextSearch() }
        if version <= 13 { try addPublicationDetails() }
        try markReferenceLists()
        hasOutdatedSchema = false
        // Gives back the space of an older search table; without room to do so, new files use that space.
        if version <= 12 {
          _ = try? run("VACUUM")
          _ = try? run("PRAGMA wal_checkpoint(TRUNCATE)")
        }
      }
      if !hasOutdatedSchema { try createSchema() }
      Storage.restrictFilePermissions()
    }
  }
  deinit { sqlite3_close(connection) }

  /// Lets SQL call a text function, so filters and upgrades use the same rules as the rest of the app.
  private func addTextFunction(_ name: String, _ function: @escaping (String) -> String) {
    final class TextFunction {
      let call: (String) -> String
      init(_ call: @escaping (String) -> String) { self.call = call }
    }
    sqlite3_create_function_v2(
      connection, name, 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, Unmanaged.passRetained(TextFunction(function)).toOpaque(),
      { context, _, arguments in
        let function = Unmanaged<TextFunction>.fromOpaque(sqlite3_user_data(context)!).takeUnretainedValue()
        let text = sqlite3_value_text(arguments![0]).map { String(cString: $0) } ?? ""
        sqlite3_result_text(context, function.call(text), -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      }, nil, nil, { Unmanaged<TextFunction>.fromOpaque($0!).release() })
  }

  private func createSchema() throws {
    try run("CREATE TABLE IF NOT EXISTS state(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    try run(
      """
      CREATE TABLE IF NOT EXISTS documents(
          source_id TEXT UNIQUE NOT NULL, path TEXT PRIMARY KEY, file_identity TEXT NOT NULL,
          title TEXT NOT NULL, page_count INTEGER NOT NULL, warning TEXT NOT NULL,
          sha256 TEXT NOT NULL, title_keywords TEXT NOT NULL, author TEXT NOT NULL,
          attribution TEXT NOT NULL, running_heads TEXT NOT NULL DEFAULT '',
          copying_restricted INTEGER NOT NULL DEFAULT 0, publisher TEXT NOT NULL DEFAULT '',
          published_year TEXT NOT NULL DEFAULT '', first_published_year TEXT NOT NULL DEFAULT '')
      """)
    try run("CREATE INDEX IF NOT EXISTS documents_by_sha256 ON documents(sha256)")
    try run(
      """
      CREATE TABLE IF NOT EXISTS page_texts(
          id INTEGER PRIMARY KEY, sha256 TEXT UNIQUE NOT NULL, use_count INTEGER NOT NULL,
          is_reference_list INTEGER NOT NULL DEFAULT 0)
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS document_pages(
          source_id TEXT NOT NULL, page INTEGER NOT NULL, text_id INTEGER NOT NULL,
          page_label TEXT NOT NULL DEFAULT '', recognized INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY(source_id, page)) WITHOUT ROWID
      """)
    try run(
      "CREATE INDEX IF NOT EXISTS document_pages_by_text ON document_pages(text_id, source_id)")
    try createRecognitionQueue()
    try run(
      """
      CREATE TABLE IF NOT EXISTS subject_citations(
          text_id INTEGER NOT NULL, pack TEXT NOT NULL, work TEXT NOT NULL,
          first_position INTEGER NOT NULL, last_position INTEGER NOT NULL, cited_as TEXT NOT NULL)
      """)
    try run(
      """
      CREATE INDEX IF NOT EXISTS subject_citations_by_position
      ON subject_citations(pack, work, first_position, last_position)
      """)
    try run("CREATE INDEX IF NOT EXISTS subject_citations_by_text ON subject_citations(text_id)")
    try createTextSearch()
    try createStemSearch()
    try run("PRAGMA user_version=\(Store.schemaVersion)")
  }

  /// PDF pages without usable text or with misread letters, waiting to be read from their image.
  private func createRecognitionQueue() throws {
    try run(
      """
      CREATE TABLE IF NOT EXISTS pages_to_recognize(
          source_id TEXT NOT NULL, page INTEGER NOT NULL, page_label TEXT NOT NULL,
          PRIMARY KEY(source_id, page)) WITHOUT ROWID
      """)
  }

  /// Version 6 skipped scanned pages; their files are read again on the next check.
  private func addPageRecognition() throws {
    try transaction {
      try run("ALTER TABLE document_pages ADD COLUMN recognized INTEGER NOT NULL DEFAULT 0")
      try createRecognitionQueue()
      try run(
        "UPDATE documents SET file_identity='', sha256='' WHERE warning LIKE '% pages without text' OR warning=?",
        [noTextWarning])
      try run("PRAGMA user_version=7")
    }
  }

  /// Version 7 kept misread letter pairs; those PDF pages wait to be checked against their image.
  private func queueMisreadLetterPairs() throws {
    try transaction {
      for pdf in try run("SELECT source_id FROM documents WHERE lower(path) LIKE '%.pdf'") {
        let pages = try run(
          """
          SELECT p.page, p.page_label, t.body FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
          WHERE p.source_id=? AND p.recognized=0
          """, [pdf[0]])
        for page in pages where mayHaveMisreadLetterPairs(page[2]) {
          try run(
            "INSERT OR IGNORE INTO pages_to_recognize VALUES(?,CAST(? AS INTEGER),?)", [pdf[0], page[0], page[1]])
        }
      }
      try run(
        "UPDATE documents SET warning=? WHERE warning='' AND source_id IN (SELECT source_id FROM pages_to_recognize)",
        [awaitingRecognitionWarning])
      try run("PRAGMA user_version=8")
    }
  }

  /// Version 8 ranked running heads like any other text.
  private func addRunningHeads() throws {
    try transaction {
      try run("ALTER TABLE documents ADD COLUMN running_heads TEXT NOT NULL DEFAULT ''")
      for pdf in try run("SELECT source_id FROM documents WHERE lower(path) LIKE '%.pdf'") {
        try updateRunningHeads(of: pdf[0])
      }
      try run("PRAGMA user_version=9")
    }
  }

  /// Version 9 gave up on files over 256 MB and long PDFs; they are read again on the next check.
  private func rereadLargeFiles() throws {
    try transaction {
      try run(
        """
        UPDATE documents SET file_identity='', sha256=''
        WHERE warning IN ('File exceeds 256 MB', 'File needs too much memory')
        """)
      try run("PRAGMA user_version=10")
    }
  }

  /// Version 10 listed PDFs that forbid copying like locked ones; reading them again tells which can be offered.
  private func separateCopyRestrictedPDFs() throws {
    try transaction {
      try run("ALTER TABLE documents ADD COLUMN copying_restricted INTEGER NOT NULL DEFAULT 0")
      try run(
        "UPDATE documents SET file_identity='', sha256='' WHERE warning=? AND lower(path) LIKE '%.pdf'", [lockedWarning])
      try run("PRAGMA user_version=11")
    }
  }

  /// Version 11 read PDFs marked "no copying" only after the researcher switched that on.
  private func rereadCopyRestrictedPDFs() throws {
    try transaction {
      try run(
        "UPDATE documents SET file_identity='', sha256='', warning='' WHERE warning='Copying restricted by publisher'")
      try run("DELETE FROM state WHERE key='reads_copy_restricted'")
    }
  }

  /// Version 12 missed words split at a line end, and up to version 11 other word forms had no score.
  private func rebuildTextSearch() throws {
    try transaction {
      try run("ALTER TABLE text_search RENAME TO older_text_search")
      try createTextSearch()
      try run(
        """
        INSERT INTO text_search(rowid,body,title_keywords,folded_body,folded_title,rejoined)
        SELECT rowid,body,title_keywords,folded_body,folded_title,rejoined_words(body) FROM older_text_search
        """)
      try run("DROP TABLE older_text_search")
      try run("DROP TABLE IF EXISTS stem_search")
      try createStemSearch()
      try run("INSERT INTO stem_search(rowid,body,title_keywords) \(stemmedText) FROM text_search")
      try rereadPagesWithoutText()
      try run("PRAGMA user_version=13")
    }
  }

  /// Version 13 showed only the author, just as the file's own properties spelled it.
  private func addPublicationDetails() throws {
    try transaction {
      for column in ["publisher", "published_year", "first_published_year"] {
        try run("ALTER TABLE documents ADD COLUMN \(column) TEXT NOT NULL DEFAULT ''")
      }
      for document in try run("SELECT source_id FROM documents WHERE page_count>0") {
        try updatePublicationDetails(of: document[0])
      }
      try run("PRAGMA user_version=14")
    }
  }

  /// Version 14 ranked reference lists and book indexes like any other page.
  private func markReferenceLists() throws {
    try transaction {
      try run("ALTER TABLE page_texts ADD COLUMN is_reference_list INTEGER NOT NULL DEFAULT 0")
      try run(
        """
        UPDATE page_texts SET is_reference_list=1 WHERE id IN (
          SELECT rowid FROM text_search WHERE is_reference_list_or_index(body)='1')
        """)
      try run("PRAGMA user_version=\(Store.schemaVersion)")
    }
  }

  /// Caller holds a transaction. Version 12 and older took a page for empty when macOS failed to read its image,
  /// so PDF pages without text, or with too little for a page, wait to be read once more.
  private func rereadPagesWithoutText() throws {
    // The length check only spares the slower count for ordinary pages.
    try run(
      """
      INSERT OR IGNORE INTO pages_to_recognize
      SELECT p.source_id, p.page, p.page_label FROM document_pages p
      JOIN documents d ON d.source_id=p.source_id JOIN text_search t ON t.rowid=p.text_id
      WHERE lower(d.path) LIKE '%.pdf' AND d.sha256!='' AND p.recognized=0 AND length(t.body)<1000
        AND CAST(useful_character_count(t.body) AS INTEGER)<\(minimumPageCharacters)
      """)
    try run(
      """
      WITH RECURSIVE numbers(page) AS (
        SELECT 1 UNION ALL SELECT page+1 FROM numbers WHERE page<(SELECT max(page_count) FROM documents))
      INSERT OR IGNORE INTO pages_to_recognize
      SELECT d.source_id, n.page, '' FROM documents d JOIN numbers n ON n.page<=d.page_count
      WHERE lower(d.path) LIKE '%.pdf' AND d.sha256!='' AND NOT EXISTS(
        SELECT 1 FROM document_pages p WHERE p.source_id=d.source_id AND p.page=n.page)
      """)
    try run(
      """
      UPDATE documents SET warning=? WHERE warning IN ('',?)
        AND source_id IN (SELECT source_id FROM pages_to_recognize)
      """, [awaitingRecognitionWarning, noTextWarning])
  }

  /// Rows share ids with page_texts. Folded columns are empty unless the text needs folding, and `rejoined`
  /// is empty unless a line end or a joined letter hides a word.
  private func createTextSearch() throws {
    try run(
      """
      CREATE VIRTUAL TABLE IF NOT EXISTS text_search USING fts5(
          body, title_keywords, folded_body, folded_title, rejoined,
          tokenize='unicode61 remove_diacritics 2')
      """)
  }

  /// English word stems, so "condition" also finds "conditions". It stores no text, so a row
  /// can only be removed by passing the text it was added with.
  private func createStemSearch() throws {
    try run(
      """
      CREATE VIRTUAL TABLE IF NOT EXISTS stem_search USING fts5(
          body, title_keywords, content='',
          tokenize='porter unicode61 remove_diacritics 2')
      """)
  }

  private var stemmedText: String { "SELECT rowid,body||' '||coalesce(rejoined,''),title_keywords" }

  /// Caller holds a transaction. Call after the text is in text_search.
  func addStems(ofText textID: String) throws {
    try run(
      """
      INSERT INTO stem_search(rowid,body,title_keywords) \(stemmedText)
      FROM text_search WHERE rowid=CAST(? AS INTEGER)
      """, [textID])
  }

  /// Caller holds a transaction. Call before the text leaves text_search.
  func removeStems(ofText textID: String) throws {
    try run(
      """
      INSERT INTO stem_search(stem_search,rowid,body,title_keywords)
      SELECT 'delete',* FROM (\(stemmedText) FROM text_search WHERE rowid=CAST(? AS INTEGER))
      """, [textID])
  }

  /// Caller holds a transaction. Only PDFs have printed pages that carry running heads.
  func updateRunningHeads(of sourceID: String) throws {
    let pages = try run(
      """
      SELECT t.body FROM document_pages p JOIN text_search t ON t.rowid=p.text_id
      WHERE p.source_id=? ORDER BY p.page
      """, [sourceID]
    ).map { $0[0] }
    try run(
      "UPDATE documents SET running_heads=? WHERE source_id=? AND lower(path) LIKE '%.pdf'",
      [runningHeads(inPages: pages).sorted().joined(separator: "\n"), sourceID])
  }

  static func openRepairingIfNeeded() throws -> Store {
    do {
      let store = try Store(writable: true)
      guard try store.run("PRAGMA quick_check").first?.first == "ok" else {
        throw LibraryError(.databaseFailed, detail: "quick_check failed", sqliteCode: SQLITE_CORRUPT)
      }
      // Pilot 0.2 kept the folder only inside the index.
      let folder = try store.value(for: "root")
      if SavedFolder.load() == nil, !folder.isEmpty {
        try SavedFolder(path: folder, identity: try store.value(for: "identity")).save()
      }
      return store.hasOutdatedSchema ? try rebuildIndex() : store
    } catch let error as LibraryError where error.isCorruptIndex {
      return try rebuildIndex()
    }
  }

  static func rebuildIndex() throws -> Store {
    try Storage.createPrivateFolder()
    guard let lock = IndexLock(waitingUpTo: 10) else { throw LibraryError(.indexBusy) }
    return try withExtendedLifetime(lock) {
      let previous = try? Store(writable: true)
      let switchedOnPacks = previous?.switchedOnPacksToKeep() ?? ""
      for suffix in ["", "-wal", "-shm"] {
        try? FileManager.default.removeItem(atPath: Storage.indexFile.path + suffix)
      }
      let store = try Store(writable: true)
      try store.keepSwitchedOnPacks(switchedOnPacks)
      if let saved = SavedFolder.load() {
        let folder = URL(fileURLWithPath: saved.path, isDirectory: true)
        let unchanged = fileIdentity(folder, isDirectory: true) == saved.identity
        try store.replaceIndex(with: unchanged ? folder : nil)
      }
      return store
    }
  }

  @discardableResult
  func run(_ sql: String, _ parameters: [String] = []) throws -> [Row] {
    var prepared: OpaquePointer?
    guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK,
      let statement = prepared
    else { throw lastError }
    defer { sqlite3_finalize(statement) }
    for (position, value) in parameters.enumerated() {
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard sqlite3_bind_text(statement, Int32(position + 1), value, -1, transient) == SQLITE_OK
      else { throw lastError }
    }
    var rows = [Row]()
    defer { lastInsertedRowID = sqlite3_last_insert_rowid(connection) }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return rows
      case SQLITE_ROW:
        rows.append(
          (0..<sqlite3_column_count(statement)).map {
            sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
          })
      default: throw lastError
      }
    }
  }

  func transaction(_ body: () throws -> Void) throws {
    try run("BEGIN IMMEDIATE")
    do {
      try body()
      try run("COMMIT")
    } catch {
      _ = try? run("ROLLBACK")
      throw error
    }
  }

  func value(for key: String) throws -> String {
    try run("SELECT value FROM state WHERE key=?", [key]).first?.first ?? ""
  }

  func setValue(_ value: String, for key: String) throws {
    try run("INSERT OR REPLACE INTO state VALUES(?,?)", [key, value])
  }

  /// Switched-on packs outlive a rebuild. An index from before packs existed keeps Bible search
  /// on when it holds Scripture citations, so an upgrade changes nothing for its researcher.
  func switchedOnPacksToKeep() -> String {
    if let saved = try? run("SELECT value FROM state WHERE key=?", [switchedOnPacksKey]).first?.first {
      return saved
    }
    let legacyCitation = try? run("SELECT 1 FROM scripture_citations LIMIT 1").first
    return legacyCitation == nil ? "" : "bible"
  }

  func keepSwitchedOnPacks(_ packIDs: String) throws {
    if !packIDs.isEmpty { try setValue(packIDs, for: switchedOnPacksKey) }
  }

  func selectedFolder() throws -> URL {
    let path = try value(for: "root")
    guard !path.isEmpty else { throw LibraryError(.noFolder) }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    guard let identity = fileIdentity(folder, isDirectory: true),
      identity == (try value(for: "identity"))
    else {
      throw LibraryError(.folderUnavailable)
    }
    return folder
  }

  func chooseFolder(_ folder: URL?) throws {
    try Storage.createPrivateFolder()
    guard let lock = IndexLock(waitingUpTo: 10) else { throw LibraryError(.indexBusy) }
    try withExtendedLifetime(lock) {
      // Choosing the folder in use again keeps what was read, which may have taken hours.
      if let folder, let current = try? selectedFolder(), canonicalPath(folder) == current.path {
        try SavedFolder(path: current.path, identity: try value(for: "identity")).save()
      } else {
        try replaceIndex(with: folder)
      }
    }
  }

  /// Caller holds the index lock.
  private func replaceIndex(with folder: URL?) throws {
    let resolved = folder.flatMap(canonicalPath).map { URL(fileURLWithPath: $0, isDirectory: true) }
    // A chosen folder that has gone, such as a disconnected disk, must not count as removing the library.
    if folder != nil && resolved == nil { throw LibraryError(.folderUnavailable) }
    let identity = resolved.flatMap { fileIdentity($0, isDirectory: true) }
    if let resolved {
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let storage = Storage.folder.path
      guard identity != nil, resolved.path != "/", resolved.path != home,
        !storage.hasPrefix(resolved.path + "/"), !resolved.path.hasPrefix(storage + "/"),
        resolved.path != storage
      else { throw LibraryError(.folderNotAllowed) }
    }
    try transaction {
      // Deleting rows alone can leave old terms in the FTS shadow tables.
      try run("DROP TABLE text_search")
      try run("DROP TABLE stem_search")
      try createTextSearch()
      try createStemSearch()
      try run("DELETE FROM document_pages")
      try run("DELETE FROM pages_to_recognize")
      try run("DELETE FROM subject_citations")
      try run("DELETE FROM page_texts")
      try run("DELETE FROM documents")
      let switchedOnPacks = switchedOnPacksToKeep()
      try run("DELETE FROM state")
      try keepSwitchedOnPacks(switchedOnPacks)
      if let resolved, let identity {
        try setValue(resolved.path, for: "root")
        try setValue(identity, for: "identity")
      }
    }
    try run("PRAGMA wal_checkpoint(TRUNCATE)")
    try run("VACUUM")
    try run("PRAGMA wal_checkpoint(TRUNCATE)")
    try? FileManager.default.removeItem(at: Storage.lastLookupFile)
    if let resolved, let identity {
      try SavedFolder(path: resolved.path, identity: identity).save()
    } else {
      SavedFolder.clear()
    }
  }

  /// Searchable PDFs that open normally but are marked "no copying" by their publisher.
  func copyRestrictedPaths() throws -> [String] {
    try run("SELECT path FROM documents WHERE copying_restricted=1 AND page_count>0 ORDER BY path").map { $0[0] }
  }

  /// Caller holds a transaction.
  func removeDocument(_ sourceID: String) throws {
    try removePages(ofDocument: sourceID)
    try run("DELETE FROM documents WHERE source_id=?", [sourceID])
  }

  /// Caller holds a transaction.
  private func removePages(ofDocument sourceID: String) throws {
    let textIDs = try run(
      "SELECT DISTINCT text_id FROM document_pages WHERE source_id=?", [sourceID]
    ).map { $0[0] }
    try run("DELETE FROM document_pages WHERE source_id=?", [sourceID])
    try run("DELETE FROM pages_to_recognize WHERE source_id=?", [sourceID])
    for textID in textIDs { try releaseText(textID) }
  }

  /// Caller holds a transaction and has removed a page that used this text.
  func releaseText(_ textID: String) throws {
    try run(
      """
      UPDATE page_texts SET use_count=(SELECT count(*) FROM document_pages WHERE text_id=?1)
      WHERE id=CAST(?1 AS INTEGER)
      """, [textID])
    let useCount = try run(
      "SELECT use_count FROM page_texts WHERE id=CAST(? AS INTEGER)", [textID]
    ).first?.first
    if useCount == "0" {
      try removeStems(ofText: textID)
      try run("DELETE FROM text_search WHERE rowid=CAST(? AS INTEGER)", [textID])
      try run("DELETE FROM subject_citations WHERE text_id=CAST(? AS INTEGER)", [textID])
      try run("DELETE FROM page_texts WHERE id=CAST(? AS INTEGER)", [textID])
    } else {
      try refreshTitleKeywords(ofText: textID)
    }
  }

  /// A shared text is searchable by the titles of every file containing it.
  func refreshTitleKeywords(ofText textID: String) throws {
    let keywords = try run(
      """
      SELECT DISTINCT d.title_keywords FROM document_pages p
      JOIN documents d ON d.source_id=p.source_id
      WHERE p.text_id=CAST(? AS INTEGER) ORDER BY d.path LIMIT 12
      """, [textID]
    ).map { $0[0] }
    let combined = String(keywords.joined(separator: " · ").prefix(2000))
    try removeStems(ofText: textID)
    try run(
      "UPDATE text_search SET title_keywords=?, folded_title=? WHERE rowid=CAST(? AS INTEGER)",
      [combined, foldedIfNeeded(combined), textID])
    try addStems(ofText: textID)
  }

  func coverage() throws -> JSONObject {
    let counts = try run(
      """
      SELECT count(*),
          coalesce(sum(EXISTS(SELECT 1 FROM document_pages p WHERE p.source_id=documents.source_id)),0),
          coalesce(sum(warning!=''),0),
          coalesce(sum(warning=?),0), coalesce(sum(warning IN (?,?,?)),0) FROM documents
      """, [notDownloadedWarning, kindleWarning, googleDocsWarning, pagesWarning])[0]
    return [
      "total_files": Int(counts[0]) ?? 0,
      "searchable_files": Int(counts[1]) ?? 0,
      "files_with_warnings": Int(counts[2]) ?? 0,
      "files_not_downloaded": Int(counts[3]) ?? 0,
      "unreadable_formats": Int(counts[4]) ?? 0,
      "last_scan": try value(for: "lastScan"),
      "scan_status": try scanStatus(),
    ]
  }

  /// A crashed scan leaves "scanning" behind.
  func scanStatus() throws -> String {
    let status = try value(for: "status")
    return status == "scanning" && !IndexLock.isHeld ? "interrupted" : status
  }
}

enum DocumentFormat: String, CaseIterable, Sendable {
  case pdf, epub, docx, doc, rtf, odt, txt

  init?(path: String) { self.init(rawValue: (path as NSString).pathExtension.lowercased()) }

  /// Only PDFs have fixed pages. Other formats are cut into numbered sections at paragraph breaks.
  var hasFixedPages: Bool { self == .pdf }
}

let kindleWarning = "Kindle format"
let googleDocsWarning = "Google Docs link"
let pagesWarning = "Pages document"
/// Book formats found in academic folders that cannot be read, listed so the researcher knows why they are missing.
let unreadableFormatWarnings = [
  "mobi": kindleWarning, "azw": kindleWarning, "azw3": kindleWarning, "kfx": kindleWarning,
  "gdoc": googleDocsWarning, "pages": pagesWarning,
]

/// Needs a password or a bookshop's licence; never read.
let lockedWarning = "Locked or copying restricted"
let noTextWarning = "No text found · check scan"
let awaitingRecognitionWarning = "Scanned pages not read yet"
let renderCommand = "render"
let recognizeCommand = "recognize"
let maxPageImageSide = 3000
let maxRecognizedPageCharacters = 20_000
let maxPagesPerRecognition = 12

/// Fewer characters than this may be a scan with a stray page number, so the page is also recognized.
let minimumPageCharacters = 20

/// State key: pages read from their image before the current round was paused.
let pagesReadEarlierKey = "pagesReadEarlier"

/// State key: checks in a row in which no page could be recognized.
let failedRecognitionRoundsKey = "failedRecognitionRounds"
let maxFailedRecognitionRounds = 5

func usefulCharacterCount(_ text: String) -> Int {
  text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
}

struct RecognizedPage: Codable {
  let page: Int
  let text: String
}

/// Text read from page images by the reader's recognize command. Pages that could not be recognized are left out.
struct Recognition: Codable {
  var pages: [RecognizedPage] = []
  var sha256 = ""
  var warning = ""
}

let datalessFlag: UInt32 = 0x4000_0000
let notDownloadedWarning = "Not downloaded to this Mac"
let unreadableWarning = "Offline or unreadable"
let notDownloadedStatus = "some files not downloaded"

/// Online-only placeholders from iCloud Drive, Google Drive or Dropbox. Reading one would start a download.
func isNotDownloaded(_ url: URL) -> Bool {
  var info = stat()
  return lstat(url.path, &info) == 0 && info.st_flags & datalessFlag != 0
}

/// Nil for File Provider placeholders, whose contents must not be read.
func fileIdentity(_ url: URL, isDirectory: Bool = false) -> String? {
  var info = stat()
  guard lstat(url.path, &info) == 0,
    info.st_mode & S_IFMT == (isDirectory ? S_IFDIR : S_IFREG),
    info.st_flags & datalessFlag == 0, access(url.path, R_OK) == 0
  else { return nil }
  let inode = "\(info.st_dev):\(info.st_ino)"
  if isDirectory { return inode }
  let modified = info.st_mtimespec
  let changed = info.st_ctimespec
  return
    "\(inode):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec)"
}

/// Foundation's symlink resolution maps /private/tmp to /tmp, unlike the paths FileManager enumerates.
func canonicalPath(_ url: URL) -> String? {
  guard let resolved = realpath(url.path, nil) else { return nil }
  defer { free(resolved) }
  return String(cString: resolved)
}

func verifiedFile(in folder: URL, relativePath: String, expectedIdentity: String) throws -> URL {
  let file = folder.appendingPathComponent(relativePath)
  // A canonical path has no symlinks, "." or ".." components, so equality rules out escapes.
  guard !expectedIdentity.isEmpty, file.path.hasPrefix(folder.path + "/"),
    canonicalPath(file) == file.path,
    fileIdentity(file) == expectedIdentity
  else { throw LibraryError(.sourceChanged) }
  return file
}

/// Case- and accent-insensitive form of names for the author and folder filters, however the Mac stores accents.
func foldedForMatching(_ text: String) -> String {
  text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

extension Extraction {
  /// Older readers omit page labels; treat them as unlabeled rather than unreadable.
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    pages = try values.decodeIfPresent([String].self, forKey: .pages) ?? []
    pageLabels = try values.decodeIfPresent([String].self, forKey: .pageLabels) ?? []
    embeddedTitle = try values.decodeIfPresent(String.self, forKey: .embeddedTitle) ?? ""
    embeddedAuthor = try values.decodeIfPresent(String.self, forKey: .embeddedAuthor) ?? ""
    embeddedPublisher = try values.decodeIfPresent(String.self, forKey: .embeddedPublisher) ?? ""
    embeddedDate = try values.decodeIfPresent(String.self, forKey: .embeddedDate) ?? ""
    warning = try values.decodeIfPresent(String.self, forKey: .warning) ?? ""
    sha256 = try values.decodeIfPresent(String.self, forKey: .sha256) ?? ""
    pagesToRecognize = try values.decodeIfPresent([Int].self, forKey: .pagesToRecognize) ?? []
    isCopyRestricted = try values.decodeIfPresent(Bool.self, forKey: .isCopyRestricted) ?? false
  }
}

struct Extraction: Codable {
  var pages: [String] = []
  var pageLabels: [String] = []
  var embeddedTitle = ""
  var embeddedAuthor = ""
  var embeddedPublisher = ""
  var embeddedDate = ""
  var warning = ""
  var sha256 = ""
  /// Physical page numbers, not the PDF's own labels.
  var pagesToRecognize: [Int] = []
  var isCopyRestricted = false
}
