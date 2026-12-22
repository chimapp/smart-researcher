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

  @MainActor static func main() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["SR_TEST_HOME"] != nil, let readerPath = environment["SR_TEST_READER"] else {
      exit(2)
    }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let reader = URL(fileURLWithPath: readerPath)
    let library = LibraryModel(reader: reader)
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
    try await waitUntil { library.hasSearched }
    var citation = library.hits[0]
    library.showPreview(citation)
    precondition(library.preview?.document?.pageCount == 2)

    let relaunched = LibraryModel(reader: reader)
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

    relaunched.scan(retryFailed: true, trigger: .user)
    precondition(relaunched.showsCheckProgress, "a requested check shows that it is running")
    try await waitUntil { !relaunched.isBusy }
    precondition(relaunched.checkOutcome?.foundNothing == true, "a check with no changes says so")

    let pdfs = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL } ?? []
    guard let otherPDF = pdfs.first(where: { $0.pathExtension == "pdf" && $0.lastPathComponent != "Soil.pdf" })
    else { throw LibraryError(.unexpected, "The fixture needs a second PDF") }
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: otherPDF.path)
    relaunched.longWorkThreshold = 0
    relaunched.scan(trigger: .user)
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
      relaunched.pendingReading == nil && relaunched.checkOutcome?.changed == 1
        && relaunched.scanStatus == "ready", "consented reading finishes and reports the change")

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
    // Choosing the folder rebuilt the index, which gives every file a new source ID.
    relaunched.find("soil", page: 1)
    try await waitUntil { relaunched.hasSearched }
    citation = relaunched.hits[0]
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
    try await waitUntil { relaunched.hasSearched }
    precondition(
      relaunched.hits.count == 2 && relaunched.hits.allSatisfy { !$0.citedReferences.isEmpty },
      "Check a Source finds pages by Bible reference")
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
    relaunched.find(citation.sourceID, page: 2)
    try await waitUntil { relaunched.hasSearched }
    precondition(relaunched.hits.first?.text.contains("soil") == true)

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
    let waitingPage = CGContext(waitingPDF as CFURL, mediaBox: &pageBox, nil)!
    waitingPage.beginPDFPage(nil)
    waitingPage.fill(CGRect(x: 50, y: 50, width: 200, height: 300))
    waitingPage.endPDFPage()
    waitingPage.closePDF()
    let pausing = LibraryModel(reader: stuckReader, refreshesAutomatically: false)
    try await waitUntil { pausing.progress.isRecognizing || (!pausing.isBusy && pausing.hasFolder) }
    if !pausing.isScanning { pausing.scan(trigger: .user) }
    try await waitUntil { pausing.progress.isRecognizing }
    let pauseClicked = Date()
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    precondition(Date().timeIntervalSince(pauseClicked) < 3, "a pause does not wait for the pages being read")
    precondition(pausing.isPaused)
    try FileManager.default.copyItem(at: otherPDF, to: addedPDF)
    pausing.scan(retryFailed: true, trigger: .user)
    try await waitUntil { !pausing.isBusy }
    precondition(
      pausing.isPaused && pausing.checkOutcome?.added == 1 && pausing.readingToConfirm == nil
        && pausing.pendingReading == nil, "a check during a pause adds new files and stays paused")
    pausing.continueReading()
    precondition(!pausing.isPaused, "continuing ends the pause")
    try await waitUntil { pausing.progress.isRecognizing }
    pausing.pauseScan()
    try await waitUntil { !pausing.isBusy }
    try FileManager.default.removeItem(at: waitingPDF)
    try FileManager.default.removeItem(at: addedPDF)

    let restrictedPDF = folder.appendingPathComponent("Restricted.pdf")
    let restrictions = [kCGPDFContextOwnerPassword: "fictional-owner", kCGPDFContextAllowsCopying: false] as CFDictionary
    let restricted = CGContext(restrictedPDF as CFURL, mediaBox: &pageBox, restrictions)!
    restricted.beginPDFPage(nil)
    restricted.textPosition = CGPoint(x: 20, y: 200)
    CTLineDraw(
      CTLineCreateWithAttributedString(NSAttributedString(string: "A fictional saffron ledger from the archive")), restricted)
    restricted.endPDFPage()
    restricted.closePDF()
    relaunched.scan(trigger: .user)
    try await waitUntil { !relaunched.isBusy }
    let searchableBefore = relaunched.searchableFiles
    precondition(relaunched.copyRestrictedFileCount == 1, "a copy-restricted PDF is offered, not read")
    relaunched.scan(trigger: .user)
    relaunched.switchCopyRestrictedReading(on: true)
    try await waitUntil { !relaunched.isBusy }
    precondition(
      relaunched.readsCopyRestricted && relaunched.copyRestrictedFileCount == 0 && !relaunched.isPaused
        && relaunched.searchableFiles == searchableBefore + 1, "confirming during a check reads it and carries on")
    relaunched.switchCopyRestrictedReading(on: false)
    try await waitUntil { !relaunched.isBusy }
    precondition(
      !relaunched.readsCopyRestricted && relaunched.copyRestrictedFileCount == 1
        && relaunched.searchableFiles == searchableBefore, "switching off forgets it")
    try FileManager.default.removeItem(at: restrictedPDF)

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
    print("PASS: desktop model selects, indexes, previews, reopens, checks, asks before long reads, pauses at once and stays paused during a check, switches reference search and copy-restricted reading, codes errors, forgets, tests the connector and uninstalls")
  }
}
