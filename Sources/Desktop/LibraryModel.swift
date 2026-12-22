import OSLog
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum BundledHelpers {
  static func url(named name: String) -> URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)")
  }
}

final class ScanCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var requested = false
  func cancel() { lock.withLock { requested = true } }
  var isCancelled: Bool { lock.withLock { requested } }
}

enum BackgroundActivity {
  case checkingIndex, preparingFolder, forgettingLibrary, repairingIndex
}

struct SubjectPackSwitch: Identifiable {
  let packID: String
  let seconds: TimeInterval
  var id: String { packID }
}

/// Only a check the researcher asked for reports that it found nothing.
enum ScanTrigger { case automatic, check, reading }

/// The progress bar. It outlives a single scan, so continuing or checking for new files does not make it flash.
struct ReadingStatus: Equatable {
  var readsPages: Bool
  var done: Int
  var total: Int
  var secondsRemaining: TimeInterval?
}

enum ConnectorCheck: Equatable {
  case checking
  case working
  case failed
}

/// Starts the bundled connector the way ChatGPT does and waits for its tool list.
nonisolated func checkConnector(at helper: URL, timeout: TimeInterval = 10) throws {
  // A connector that exits early must not take the app down with it.
  signal(SIGPIPE, SIG_IGN)
  let process = Process()
  process.executableURL = helper
  let input = Pipe()
  let output = Pipe()
  process.standardInput = input
  process.standardOutput = output
  process.standardError = FileHandle.nullDevice
  do { try process.run() } catch {
    throw LibraryError(.connectorNotResponding, detail: "launch failed: \(error)")
  }
  defer { if process.isRunning { process.terminate() } }
  let requests = [
    #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"connection-test","version":"1"}}}"#,
    #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
    #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
  ]
  try? input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
  try? input.fileHandleForWriting.close()
  let finished = DispatchSemaphore(value: 0)
  let received = LockedData()
  DispatchQueue.global().async {
    received.set(output.fileHandleForReading.readDataToEndOfFile())
    finished.signal()
  }
  if finished.wait(timeout: .now() + timeout) == .timedOut {
    process.terminate()
    throw LibraryError(.connectorNotResponding, detail: "no reply within \(Int(timeout)) s")
  }
  let toolNames = String(decoding: received.value, as: UTF8.self).split(separator: "\n").lazy
    .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSONObject }
    .first { $0["id"] as? Int == 2 }
    .flatMap { ($0["result"] as? JSONObject)?["tools"] as? [JSONObject] }?
    .compactMap { $0["name"] as? String } ?? []
  guard toolNames.contains("search_library") else {
    throw LibraryError(.connectorNotResponding, detail: "tools/list returned \(toolNames)")
  }
}

private final class LockedData: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  var value: Data { lock.withLock { data } }
  func set(_ newValue: Data) { lock.withLock { data = newValue } }
}

struct ReadingEstimate: Identifiable {
  let id = UUID()
  let count: Int
  var pagesToRecognize = 0
  let seconds: TimeInterval
}

struct CheckOutcome: Equatable {
  let added: Int
  let changed: Int
  let removed: Int
  var foundNothing: Bool { added == 0 && changed == 0 && removed == 0 }
}

private enum ScanEnd {
  case finished(ScanProgress)
  case needsApproval(ScanProgress)
  case cancelled
  case failed(LibraryError?)
}

/// Measured on an M1 with three-thousand-character pages, with a margin.
private let secondsToFindReferencesPerPage: TimeInterval = 0.0005

/// Measured on an M1, both recognition passes included, with a margin.
private let secondsToRecognizePage: TimeInterval = 0.5

/// Rough cost of PDFKit extraction on an M1, corrected by what this Mac actually measures.
func estimatedReadingSeconds(count: Int, bytes: Int64, pagesToRecognize: Int = 0, speedFactor: Double) -> TimeInterval {
  (Double(count) * 0.1 + Double(bytes) / 1_048_576 * 0.05 + Double(pagesToRecognize) * secondsToRecognizePage)
    * speedFactor
}

private let errorLog = Logger(subsystem: "local.smartresearcher.pilot", category: "errors")
private let speedFactorKey = "readingSpeedFactor"
private let shortestVisibleCheck: TimeInterval = 0.8
/// Reading a few files takes less than this and shows no progress bar.
private let delayBeforeFileProgress: TimeInterval = 1
private let connectedKey = "chatGPTHasSearched"
/// Recent ChatGPT desktop builds use the Codex identifier.
private let chatGPTBundleIDs = ["com.openai.chat", "com.openai.codex"]

@MainActor
final class LibraryModel: ObservableObject {
  @Published var folderPath = ""
  @Published var totalFiles = 0
  @Published var searchableFiles = 0
  @Published var fileWarnings: [FileWarning] = []
  @Published var lastScan: Date?
  @Published var scanStatus = ""
  @Published var isScanning = false
  @Published var progress = ScanProgress()
  @Published var readingStartedAt: Date?
  @Published var recognitionStartedAt: Date?
  /// Pages read before a pause do not count toward the reading speed.
  var pagesReadBeforeResuming = 0
  @Published var activity: BackgroundActivity?
  @Published var indexBytes: Int64 = 0
  /// Set by Pause and kept until the researcher continues, so nothing long starts by itself.
  @Published var isPaused = false
  @Published var showsCheckProgress = false
  @Published var checkOutcome: CheckOutcome?
  @Published var reading: ReadingStatus?
  var outcomeDisplaySeconds: TimeInterval = 8
  private var outcomeDismissal: Task<Void, Never>?
  /// Found by an automatic check that a click joined, so the click's own result includes it.
  private var joinedOutcome: CheckOutcome?
  private var joinsRunningCheck = false
  /// Continue or Start Reading was clicked while a check was running.
  private var readingRequested = false
  @Published var pendingReading: ReadingEstimate?
  @Published var readingToConfirm: ReadingEstimate?
  @Published var fullRereadToConfirm: ReadingEstimate?
  @Published var subjectPackToConfirm: SubjectPackSwitch?
  @Published var switchedOnPacks: Set<String> = []
  @Published var switchingPack: String?
  /// Set only when a switch is still running after a second, so quick switches show no spinner.
  @Published var isSwitchingPackSlowly = false
  @Published var readsCopyRestricted = false
  @Published var confirmingCopyRestricted = false
  @Published var isSwitchingCopyRestricted = false
  /// Files to read when a pause began, so the count carries on instead of starting over.
  private var filesToReadBeforePausing = 0
  /// Check for New Files was clicked while another check or the page reading was running.
  private var checkRequested = false
  private var savedPageCount = 0
  /// Work estimated above this many seconds waits for the user's consent.
  var longWorkThreshold: TimeInterval = 60
  @Published var hasConnectedChatGPT = UserDefaults.standard.bool(forKey: connectedKey)
  @Published var problem: LibraryError?
  @Published var lastToolRequest: Date?
  @Published var connectorCheck: ConnectorCheck?
  @Published var hits: [Hit] = []
  @Published var hasSearched = false
  @Published var preview: Preview?
  private var activeScan: ScanCancellation?
  var nextScan = Date.distantPast
  private var filesApproved = false
  /// Pages read from their image are approved on their own: how many is known only after the files are read.
  private var pagesApproved = false
  private var latestRequest = UUID()
  private let reader: URL
  var hasFolder: Bool { !folderPath.isEmpty }
  var hasFilesNotDownloaded: Bool {
    scanStatus == notDownloadedStatus || fileWarnings.contains { $0.message == notDownloadedWarning }
  }
  var copyRestrictedFileCount: Int { fileWarnings.filter { $0.message == copyingRestrictedWarning }.count }
  var isBusy: Bool { activity != nil || isScanning || switchingPack != nil || isSwitchingCopyRestricted }

  var filesToRead: Int { max(progress.needsReading, filesToReadBeforePausing) }
  var filesRead: Int { filesToRead - progress.needsReading + progress.handled }
  /// A check does not count, so buttons do not flicker each time one runs.
  private var isReading: Bool { isScanning && !isPaused && reading != nil }
  private var isSwitching: Bool { activity != nil || switchingPack != nil || isSwitchingCopyRestricted }
  var canCheckForNewFiles: Bool {
    !isSwitching && !checkRequested && !showsCheckProgress && (!isReading || reading?.readsPages == true)
  }
  /// Changing or removing the folder discards what was read, so reading has to be paused first.
  var canChangeFolder: Bool { !isSwitching && !isReading }

  /// Nil until enough has been read to estimate the rest.
  var secondsRemaining: TimeInterval? {
    if progress.isRecognizing {
      let pagesReadNow = progress.pagesRecognized - pagesReadBeforeResuming
      guard let recognitionStartedAt, pagesReadNow > 0, progress.pagesToRecognize > progress.pagesRecognized
      else { return nil }
      let elapsed = Date().timeIntervalSince(recognitionStartedAt)
      guard elapsed > 5 else { return nil }
      return elapsed / Double(pagesReadNow) * Double(progress.pagesToRecognize - progress.pagesRecognized)
    }
    guard let readingStartedAt, progress.handled >= 3, progress.needsReading > progress.handled else {
      return nil
    }
    let elapsed = Date().timeIntervalSince(readingStartedAt)
    guard elapsed > 5 else { return nil }
    return elapsed / Double(progress.handled) * Double(progress.needsReading - progress.handled)
  }

  init(reader: URL = BundledHelpers.url(named: "PDFReader"), refreshesAutomatically: Bool = true) {
    self.reader = reader
    if refreshesAutomatically {
      _ = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.refreshStatus() }
      }
    }
    runInBackground(.checkingIndex) { _ = try Store.openRepairingIfNeeded() }
  }

  /// Index work can take seconds on a large library, so it never blocks the window. Reading in progress stops first.
  private func runInBackground(
    _ kind: BackgroundActivity, approvesFiles: Bool = false, retryFailed: Bool = false,
    trigger: ScanTrigger = .automatic, _ work: @escaping @Sendable () throws -> Void
  ) {
    guard activity == nil else { return }
    activity = kind
    Task {
      let wasPaused = isPaused || isReading
      await stopReading()
      clearResults()
      forgetReadingChoices()
      filesApproved = approvesFiles
      let failure = await Task.detached(priority: .userInitiated) { () -> LibraryError? in
        do {
          try work()
          return nil
        } catch { return LibraryError.wrapping(error) }
      }.value
      do { try reloadSummary() } catch { report(error) }
      if let failure {
        isPaused = wasPaused
        report(failure)
      }
      if kind == .preparingFolder || kind == .forgettingLibrary { lastToolRequest = nil }
      activity = nil
      if failure == nil && hasFolder { scan(retryFailed: retryFailed, trigger: trigger) }
    }
  }

  /// The scan's own ending has run by the time this returns. The caller keeps the model busy, so no other starts.
  private func stopReading() async {
    pauseScan()
    while isScanning || switchingPack != nil || isSwitchingCopyRestricted {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func forgetReadingChoices() {
    isPaused = false
    filesToReadBeforePausing = 0
    filesApproved = false
    pagesApproved = false
    pendingReading = nil
    readingToConfirm = nil
    checkOutcome = nil
    reading = nil
  }

  var speedFactor: Double {
    let stored = UserDefaults.standard.double(forKey: speedFactorKey)
    return stored > 0 ? stored : 1
  }

  func estimate(count: Int, bytes: Int64, pagesToRecognize: Int = 0) -> ReadingEstimate {
    ReadingEstimate(
      count: count, pagesToRecognize: pagesToRecognize,
      seconds: estimatedReadingSeconds(count: count, bytes: bytes, pagesToRecognize: pagesToRecognize, speedFactor: speedFactor))
  }

  /// Learns from file reading only; page recognition speed does not depend on file size.
  private func learnSpeed(from progress: ScanProgress, elapsed: TimeInterval) {
    guard progress.parsed >= 5, elapsed >= 5, progress.needsReading > 0, progress.pagesRecognized == 0 else { return }
    let share = Double(progress.parsed) / Double(progress.needsReading)
    let expected = estimatedReadingSeconds(
      count: progress.parsed, bytes: Int64(Double(progress.bytesToRead) * share), speedFactor: 1)
    guard expected > 0 else { return }
    let measured = min(max(elapsed / expected, 0.25), 8)
    UserDefaults.standard.set((speedFactor + measured) / 2, forKey: speedFactorKey)
  }

  /// Measures off the main thread, then asks before discarding the index.
  func requestFullReread() {
    guard hasFolder, !isBusy else { return }
    let folder = URL(fileURLWithPath: folderPath)
    Task {
      let measured = await Task.detached { measureDocuments(in: folder) }.value
      fullRereadToConfirm = estimate(count: measured.count, bytes: measured.bytes)
    }
  }

  /// The window shows plain wording and the code; the detail goes only to the private log.
  func report(_ error: Error) {
    let failure = LibraryError.wrapping(error)
    errorLog.error(
      "\(failure.code.rawValue, privacy: .public) \(failure.message, privacy: .public) \(failure.detail, privacy: .private)")
    problem = failure
  }

  func testConnector() {
    guard connectorCheck != .checking else { return }
    connectorCheck = .checking
    problem = nil
    let helper = BundledHelpers.url(named: "smart-researcher")
    Task {
      let failure = await Task.detached { () -> LibraryError? in
        do {
          try checkConnector(at: helper)
          return nil
        } catch { return LibraryError.wrapping(error) }
      }.value
      if let failure { report(failure) }
      connectorCheck = failure == nil ? .working : .failed
    }
  }

  /// Deletes the index and saved folder choice. The researcher's files are never touched.
  func removeAllData() async -> Bool {
    guard activity == nil else { return false }
    activity = .forgettingLibrary
    defer { activity = nil }
    let wasPaused = isPaused || isReading
    await stopReading()
    forgetReadingChoices()
    let failure = await Task.detached { () -> LibraryError? in
      guard FileManager.default.fileExists(atPath: Storage.folder.path) else { return nil }
      guard let lock = IndexLock(waitingUpTo: 10) else { return LibraryError(.indexBusy) }
      return withExtendedLifetime(lock) {
        do {
          try FileManager.default.removeItem(at: Storage.folder)
          return nil
        } catch { return LibraryError(.cannotRemoveData, detail: String(describing: error)) }
      }
    }.value
    if let failure {
      isPaused = wasPaused
      report(failure)
      return false
    }
    folderPath = ""
    totalFiles = 0
    searchableFiles = 0
    fileWarnings = []
    lastScan = nil
    lastToolRequest = nil
    hasConnectedChatGPT = false
    connectorCheck = nil
    return true
  }

  func repairIndex() {
    runInBackground(.repairingIndex, approvesFiles: true, retryFailed: true, trigger: .reading) {
      _ = try Store.rebuildIndex()
    }
  }

  /// Re-reads only the saved text, so it asks first only for a very large library.
  func requestSubjectPack(_ packID: String, on switchingOn: Bool) {
    let seconds = Double(savedPageCount) * secondsToFindReferencesPerPage
    if switchingOn && seconds > longWorkThreshold {
      subjectPackToConfirm = SubjectPackSwitch(packID: packID, seconds: seconds)
    } else {
      switchSubjectPack(packID, on: switchingOn)
    }
  }

  /// The switch moves at once; the index catches up in the background.
  func switchSubjectPack(_ packID: String, on switchingOn: Bool) {
    guard !isBusy else { return }
    let previous = switchedOnPacks
    if switchingOn { switchedOnPacks.insert(packID) } else { switchedOnPacks.remove(packID) }
    switchingPack = packID
    Task {
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      if switchingPack == packID { isSwitchingPackSlowly = true }
    }
    Task {
      let failure = await Task.detached(priority: .userInitiated) { () -> LibraryError? in
        do {
          try Store(writable: true).switchSubjectPack(packID, on: switchingOn)
          return nil
        } catch { return LibraryError.wrapping(error) }
      }.value
      switchingPack = nil
      isSwitchingPackSlowly = false
      if let failure {
        switchedOnPacks = previous
        report(failure)
      }
    }
  }

  /// Works while pages are being read: that reading stops, the choice is saved and reading carries on.
  func switchCopyRestrictedReading(on switchingOn: Bool) {
    guard activity == nil, switchingPack == nil, !isSwitchingCopyRestricted else { return }
    isSwitchingCopyRestricted = true
    let wasReading = isScanning
    activeScan?.cancel()
    Task {
      while isScanning { try? await Task.sleep(nanoseconds: 50_000_000) }
      let failure = await Task.detached(priority: .userInitiated) { () -> LibraryError? in
        do {
          try Store(writable: true).switchCopyRestrictedReading(on: switchingOn)
          return nil
        } catch { return LibraryError.wrapping(error) }
      }.value
      isSwitchingCopyRestricted = false
      do { try reloadSummary() } catch { report(error) }
      if wasReading { isPaused = false }
      scan(trigger: .reading)
      if let failure { report(failure) }
    }
  }

  func startPendingReading() { startReading() }

  private func startReading() {
    isPaused = false
    filesApproved = true
    pagesApproved = true
    if isScanning { readingRequested = true } else { scan(trigger: .reading) }
  }

  func reloadSummary() throws {
    let store = try Store(writable: true)
    folderPath = try store.value(for: "root")
    let coverage = try store.coverage()
    totalFiles = coverage["total_files"] as? Int ?? 0
    searchableFiles = coverage["searchable_files"] as? Int ?? 0
    // Waiting pages are shown as work to start, not as files that cannot be searched.
    fileWarnings = try store.run(
      "SELECT path, warning FROM documents WHERE warning NOT IN ('', ?) ORDER BY path", [awaitingRecognitionWarning]
    ).map { FileWarning(path: $0[0], message: $0[1]) }
    lastScan = ISO8601DateFormatter().date(from: try store.value(for: "lastScan"))
    scanStatus = try store.scanStatus()
    switchedOnPacks = Set(try store.enabledSubjectPacks().filter { !$0.isAlwaysOn }.map(\.id))
    readsCopyRestricted = try store.readsCopyRestricted()
    savedPageCount = try store.savedPageCount()
    indexBytes = ["", "-wal"].reduce(0) { total, suffix in
      let file = Storage.indexFile.path + suffix
      let attributes = try? FileManager.default.attributesOfItem(atPath: file)
      return total + ((attributes?[.size] as? Int64) ?? 0)
    }
  }

  func refreshStatus() {
    let lookup = try? Storage.lastLookupFile.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate
    if lastToolRequest != lookup { lastToolRequest = lookup }
    if lookup != nil && !hasConnectedChatGPT {
      hasConnectedChatGPT = true
      UserDefaults.standard.set(true, forKey: connectedKey)
    }
    if hasFolder && !isBusy && !isPaused && Date() >= nextScan { scan() }
  }

  /// Nil forgets the library.
  func chooseFolder(_ folder: URL?) {
    runInBackground(
      folder == nil ? .forgettingLibrary : .preparingFolder, approvesFiles: folder != nil, trigger: .reading
    ) {
      try Store(writable: true).chooseFolder(folder)
    }
  }

  private func clearResults() {
    problem = nil
    hits = []
    hasSearched = false
    preview = nil
    latestRequest = UUID()
  }

  func pauseScan() {
    checkRequested = false
    readingRequested = false
    activeScan?.cancel()
  }

  /// Joins a quiet automatic check, and interrupts hours of page reading only for as long as the check takes.
  func checkForNewFiles() {
    guard canCheckForNewFiles else { return }
    guard isScanning else { return scan(retryFailed: true, trigger: .check) }
    checkRequested = true
    joinsRunningCheck = !progress.isRecognizing
    showsCheckProgress = true
    checkOutcome = nil
    if progress.isRecognizing { activeScan?.cancel() }
  }

  func continueReading() { startReading() }

  /// A check asked for during a pause reads new files if that is quick, and leaves the long reading paused.
  func scan(retryFailed: Bool = false, trigger: ScanTrigger = .automatic) {
    guard !isBusy, hasFolder else { return }
    let staysPaused = isPaused
    let cancellation = ScanCancellation()
    activeScan = cancellation
    progress = ScanProgress()
    readingStartedAt = nil
    recognitionStartedAt = nil
    isScanning = true
    showsCheckProgress = trigger == .check || (trigger == .reading && reading == nil)
    if trigger == .check { checkOutcome = nil }
    // An automatic check keeps a message in place until it knows better, so the window does not jump.
    let problemBefore = problem?.code
    if trigger != .automatic { problem = nil }
    let reader = reader
    let filesWereApproved = filesApproved
    let pagesWereApproved = pagesApproved
    let threshold = longWorkThreshold
    let factor = speedFactor
    let startedAt = Date()
    Task {
      let end = await Task.detached(priority: .utility) { () -> ScanEnd in
        do {
          let final = try Store(writable: true).scan(
            reader: reader, retryFailed: retryFailed, isCancelled: { cancellation.isCancelled },
            approveReading: { found in
              (!staysPaused && (found.pagesToRecognize > 0 ? pagesWereApproved : filesWereApproved))
                || estimatedReadingSeconds(
                  count: found.needsReading, bytes: found.bytesToRead, pagesToRecognize: found.pagesToRecognize,
                  speedFactor: factor) <= (staysPaused && found.pagesToRecognize > 0 ? 0 : threshold)
            }
          ) { update in
            Task { @MainActor in
              guard self.activeScan === cancellation else { return }
              if !update.isFindingFiles && update.needsReading > 0 && self.readingStartedAt == nil {
                self.readingStartedAt = Date()
                Task {
                  try? await Task.sleep(nanoseconds: UInt64(delayBeforeFileProgress * 1_000_000_000))
                  if self.activeScan === cancellation { self.showReading(trigger) }
                }
              }
              if update.isRecognizing && self.recognitionStartedAt == nil {
                self.recognitionStartedAt = Date()
                self.pagesReadBeforeResuming = update.pagesRecognized
                if self.checkRequested {
                  cancellation.cancel()
                } else {
                  Task {
                    if trigger == .check { await self.keepCheckVisible(since: startedAt) }
                    guard self.activeScan === cancellation, !self.checkRequested else { return }
                    self.showsCheckProgress = false
                    self.showOutcome(of: update, trigger)
                  }
                }
              }
              self.progress = update
              self.showReading(trigger)
            }
          }
          return .finished(final)
        } catch let waiting as ReadingNeedsApproval {
          return .needsApproval(waiting.progress)
        } catch is CancellationError {
          return .cancelled
        } catch is ScanAlreadyRunning {
          return .failed(nil)
        } catch {
          return .failed(LibraryError.wrapping(error))
        }
      }.value
      // A check that finishes instantly still shows its spinner long enough to be noticed.
      if showsCheckProgress { await keepCheckVisible(since: startedAt) }
      var found: ScanProgress?
      switch end {
      case .finished(let final):
        if let readingStartedAt { learnSpeed(from: final, elapsed: Date().timeIntervalSince(readingStartedAt)) }
        filesApproved = false
        pagesApproved = false
        isPaused = false
        filesToReadBeforePausing = 0
        pendingReading = nil
        reading = nil
        // Once page reading began, the result was already shown.
        if recognitionStartedAt == nil || showsCheckProgress { found = final }
      case .needsApproval(let waiting):
        if waiting.pagesToRecognize > 0 { found = waiting }
        if !staysPaused && !readingRequested {
          reading = nil
          pendingReading = estimate(
            count: waiting.needsReading, bytes: waiting.bytesToRead, pagesToRecognize: waiting.pagesToRecognize)
          if trigger != .automatic { readingToConfirm = pendingReading }
        }
      case .cancelled:
        pendingReading = nil
        filesToReadBeforePausing = progress.isRecognizing ? 0 : filesToRead
        if joinsRunningCheck { found = progress }
      case .failed:
        if !staysPaused { reading = nil }
        joinedOutcome = nil
      }
      isScanning = false
      showsCheckProgress = false
      activeScan = nil
      nextScan = Date().addingTimeInterval(60)
      let checksAgain = checkRequested
      var readsNext = readingRequested
      if case .needsApproval = end {} else { readsNext = false }
      readingRequested = false
      checkRequested = false
      if checksAgain && joinsRunningCheck {
        joinedOutcome = found.map { CheckOutcome(added: $0.added, changed: $0.changed, removed: $0.removed) }
      } else if let found, !checksAgain {
        if case .cancelled = end {} else { showOutcome(of: found, trigger) }
      }
      joinsRunningCheck = false
      if case .cancelled = end, !checksAgain { isPaused = true }
      if case .failed = end {} else if problem?.code == problemBefore { problem = nil }
      do {
        try reloadSummary()
        if case .failed(let failure) = end {
          if let failure { report(failure) } else if trigger != .automatic { report(LibraryError(.indexBusy)) }
        } else if checksAgain {
          scan(retryFailed: true, trigger: .check)
        } else if readsNext {
          scan(trigger: .reading)
        }
      } catch { report(error) }
    }
  }

  private func keepCheckVisible(since startedAt: Date) async {
    let remaining = shortestVisibleCheck - Date().timeIntervalSince(startedAt)
    if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
  }

  private func showReading(_ trigger: ScanTrigger) {
    guard !isPaused, !progress.isFindingFiles else { return }
    if progress.isRecognizing {
      guard progress.pagesToRecognize > 0 else { return }
      setReading(readsPages: true, done: progress.pagesRecognized, total: progress.pagesToRecognize)
    } else if progress.needsReading > 0, let readingStartedAt {
      let isExpected = reading.map { !$0.readsPages } ?? (trigger == .reading)
      guard isExpected || Date().timeIntervalSince(readingStartedAt) >= delayBeforeFileProgress else { return }
      setReading(readsPages: false, done: filesRead, total: filesToRead)
      if !checkRequested { showsCheckProgress = false }
    }
  }

  private func setReading(readsPages: Bool, done: Int, total: Int) {
    let earlierEstimate = reading?.readsPages == readsPages ? reading?.secondsRemaining : nil
    reading = ReadingStatus(
      readsPages: readsPages, done: done, total: total, secondsRemaining: secondsRemaining ?? earlierEstimate)
    pendingReading = nil
  }

  private func showOutcome(of found: ScanProgress, _ trigger: ScanTrigger) {
    let outcome = CheckOutcome(
      added: found.added + (joinedOutcome?.added ?? 0), changed: found.changed + (joinedOutcome?.changed ?? 0),
      removed: found.removed + (joinedOutcome?.removed ?? 0))
    joinedOutcome = nil
    guard trigger == .check || !outcome.foundNothing else { return }
    checkOutcome = outcome
    outcomeDismissal?.cancel()
    outcomeDismissal = Task {
      try? await Task.sleep(nanoseconds: UInt64(outcomeDisplaySeconds * 1_000_000_000))
      if !Task.isCancelled { checkOutcome = nil }
    }
  }

  func find(_ query: String, page: Int) {
    let request = UUID()
    latestRequest = request
    hasSearched = false
    hits = []
    problem = nil
    Task {
      do {
        let results = try await Task.detached {
          let store = try Store()
          if query.count == 16 && query.allSatisfy(\.isHexDigit) {
            return [try store.page(query, page)]
          }
          return try store.search(query).hits
        }.value
        guard latestRequest == request else { return }
        hits = results
        hasSearched = true
      } catch {
        if latestRequest == request { report(error) }
      }
    }
  }

  func showPreview(_ hit: Hit) {
    do {
      let (current, file) = try originalFile(for: hit)
      guard current.format.hasFixedPages else {
        preview = Preview(hit: current, document: nil)
        return
      }
      guard let document = PDFDocument(url: file), document.pageCount >= hit.page else {
        throw LibraryError(.cannotOpenFile, detail: "PDFKit could not open the page")
      }
      preview = Preview(hit: current, document: document)
    } catch { report(error) }
  }

  /// Resolves only the cited, unchanged revision. Never takes a path from ChatGPT.
  func originalFile(for hit: Hit) throws -> (Hit, URL) {
    let store = try Store()
    let current = try store.page(hit.sourceID, hit.page)
    let file = try verifiedFile(
      in: store.selectedFolder(), relativePath: current.path, expectedIdentity: current.fileIdentity)
    return (current, file)
  }

  func openInDefaultViewer(_ hit: Hit) {
    do {
      let (_, file) = try originalFile(for: hit)
      guard NSWorkspace.shared.open(file) else {
        throw LibraryError(.cannotOpenFile, detail: "NSWorkspace refused to open the file")
      }
    } catch { report(error) }
  }

  func revealFolder() {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folderPath)])
  }

  static var chatGPTApplication: URL? {
    chatGPTBundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
  }

  static func openChatGPT() {
    guard let application = chatGPTApplication else { return }
    NSWorkspace.shared.openApplication(at: application, configuration: NSWorkspace.OpenConfiguration())
  }

  static func defaultViewerName(for format: DocumentFormat) -> String? {
    guard let type = UTType(filenameExtension: format.rawValue),
      let app = NSWorkspace.shared.urlForApplication(toOpen: type)
    else { return nil }
    return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
  }
}

struct FileWarning: Hashable {
  let path: String
  let message: String
}

/// A PDF page is shown as rendered; other formats have no pages, so their section text is shown.
struct Preview: Identifiable {
  let hit: Hit
  let document: PDFDocument?
  var id: String { hit.id }
}

struct PDFPageView: NSViewRepresentable {
  let preview: Preview

  func makeNSView(context: Context) -> PDFView {
    let view = PDFView()
    view.displayMode = .singlePageContinuous
    view.autoScales = true
    view.document = preview.document
    if let page = preview.document?.page(at: preview.hit.page - 1) {
      DispatchQueue.main.async { view.go(to: page) }
    }
    return view
  }

  func updateNSView(_ view: PDFView, context: Context) {}
}
