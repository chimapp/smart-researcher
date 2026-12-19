import CoreGraphics
import CoreText
import Foundation

/// Development-only driver. Never bundled with the application.
func writePDF(_ url: URL, pages: [String], author: String? = nil) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  var pageBox = CGRect(x: 0, y: 0, width: 600, height: 792)
  let metadata = author.map { [kCGPDFContextAuthor as String: $0] as CFDictionary }
  let context = CGContext(url as CFURL, mediaBox: &pageBox, metadata)!
  let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
  for text in pages {
    context.beginPDFPage(nil)
    for (lineNumber, lineText) in text.components(separatedBy: "\n").enumerated() {
      context.textPosition = CGPoint(x: 42, y: 680 - CGFloat(lineNumber) * 18)
      let line = NSAttributedString(
        string: lineText,
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }
    context.endPDFPage()
  }
  context.closePDF()
}

let environment = ProcessInfo.processInfo.environment
guard environment["SR_TEST_HOME"] != nil else { exit(2) }
let reader = URL(fileURLWithPath: environment["SR_TEST_READER"]!)
let command = CommandLine.arguments[1]
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
do {
  var store: Store { get throws { try Store(writable: true) } }
  switch command {
  case "fixtures":
    try writePDF(
      folder.appendingPathComponent("01 Commentaries/Author A - The Daily Table.pdf"),
      pages: [
        "Fictional demonstration",
        "In Psalm 23, the shepherd is a picture of daily provision for the flock.",
      ])
    try writePDF(
      folder.appendingPathComponent("02 評論/Author B - The Royal Staff.PDF"),
      pages: [
        "Fictional demonstration",
        "In Psalm 23, the shepherd is a royal title rather than a picture of daily care.",
      ])
    try writePDF(
      folder.appendingPathComponent("03 Land/Soil.pdf"),
      pages: ["", "The fallow field gives the soil time to recover."])
  case "add":
    try writePDF(
      folder.appendingPathComponent("New work.pdf"), pages: ["Previously unseen covenant passage."])
  case "replace":
    try writePDF(
      folder.appendingPathComponent("New work.pdf"), pages: ["A different theme on migration."])
  case "blank": try writePDF(folder.appendingPathComponent("Empty.pdf"), pages: [""])
  case "write":
    struct PDFSpecification: Decodable {
      let pages: [String]
      let author: String?
    }
    let specification = try JSONDecoder().decode(
      [String: PDFSpecification].self, from: FileHandle.standardInput.readToEnd() ?? Data())
    for (relativePath, pdf) in specification {
      try writePDF(folder.appendingPathComponent(relativePath), pages: pdf.pages, author: pdf.author)
    }
  case "select": try store.chooseFolder(folder)
  case "forget": try store.chooseFolder(nil)
  case "scan":
    do {
      print(try store.scan(reader: reader).parsed)
    } catch is ScanAlreadyRunning {
      print("busy")
    }
  case "open": _ = try Store.openRepairingIfNeeded()
  case "repair": _ = try Store.rebuildIndex()
  case "status": print(try store.scanStatus())
  case "bible-on", "bible-off": try store.switchSubjectPack(biblePack.id, on: command == "bible-on")
  default: exit(2)
  }
} catch {
  FileHandle.standardError.write(Data("\(LibraryError.wrapping(error).errorDescription ?? "")\n".utf8))
  exit(1)
}
