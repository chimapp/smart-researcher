import AppKit
import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// Development-only driver. Never bundled with the application.
func writePDF(
  _ url: URL, pages: [String], title: String? = nil, author: String? = nil, forbidsCopying: Bool = false,
  openPassword: String? = nil
) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  var pageBox = CGRect(x: 0, y: 0, width: 600, height: 792)
  var options = [String: Any]()
  if let title { options[kCGPDFContextTitle as String] = title }
  if let author { options[kCGPDFContextAuthor as String] = author }
  if forbidsCopying || openPassword != nil { options[kCGPDFContextOwnerPassword as String] = "fictional-owner" }
  if forbidsCopying { options[kCGPDFContextAllowsCopying as String] = false }
  if let openPassword { options[kCGPDFContextUserPassword as String] = openPassword }
  let context = CGContext(url as CFURL, mediaBox: &pageBox, options as CFDictionary)!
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

struct ScannedPageSpecification: Decodable {
  /// One string per column; empty for a page that is only a picture.
  let columns: [String]
  let hasTextLayer: Bool?
  /// Hidden text over the image that differs from it, as when a font maps a letter pair to the wrong character.
  let misreadText: String?
}

/// An A4 page image like a library photocopy: slightly tilted, blurred and grey.
func scannedPageImage(_ columns: [String]) -> CGImage {
  let width = 1240, height = 1754
  let image = NSImage(size: NSSize(width: width, height: height))
  image.lockFocusFlipped(true)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  let font = NSFont(name: "Songti TC", size: 25) ?? .systemFont(ofSize: 25)
  let style = NSMutableParagraphStyle()
  style.lineSpacing = 9
  let margin = 130.0, gap = 60.0
  let columnWidth = (Double(width) - 2 * margin - gap * Double(max(columns.count - 1, 0))) / Double(max(columns.count, 1))
  for (index, text) in columns.enumerated() {
    let frame = NSRect(x: margin + Double(index) * (columnWidth + gap), y: 150, width: columnWidth, height: 1400)
    NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style]).draw(in: frame)
  }
  if columns.isEmpty {
    NSColor.darkGray.setFill()
    NSBezierPath(ovalIn: NSRect(x: 320, y: 500, width: 600, height: 600)).fill()
  }
  image.unlockFocus()
  var picture = CIImage(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
  let extent = picture.extent
  picture = picture.transformed(by: CGAffineTransform(rotationAngle: 0.01)).applyingGaussianBlur(sigma: 0.8)
    .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 0.85, kCIInputBrightnessKey: -0.04])
  return CIContext().createCGImage(picture, from: extent)!
}

func writeScannedPDF(_ url: URL, pages: [ScannedPageSpecification]) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  var pageBox = CGRect(x: 0, y: 0, width: 595, height: 842)
  let context = CGContext(url as CFURL, mediaBox: &pageBox, nil)!
  let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
  for page in pages {
    context.beginPDFPage(nil)
    if page.hasTextLayer == true {
      for (lineNumber, lineText) in page.columns.joined(separator: "\n").components(separatedBy: "\n").enumerated() {
        context.textPosition = CGPoint(x: 42, y: 780 - CGFloat(lineNumber) * 16)
        let line = NSAttributedString(
          string: lineText, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
      }
    } else {
      context.draw(scannedPageImage(page.columns), in: pageBox)
      if let misreadText = page.misreadText {
        context.setTextDrawingMode(.invisible)
        for (lineNumber, lineText) in misreadText.components(separatedBy: "\n").enumerated() {
          context.textPosition = CGPoint(x: 42, y: 780 - CGFloat(lineNumber) * 16)
          let line = NSAttributedString(
            string: lineText, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
          CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.setTextDrawingMode(.fill)
      }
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
      let title: String?
      let author: String?
      let forbidsCopying: Bool?
      let openPassword: String?
    }
    let specification = try JSONDecoder().decode(
      [String: PDFSpecification].self, from: FileHandle.standardInput.readToEnd() ?? Data())
    for (relativePath, pdf) in specification {
      try writePDF(folder.appendingPathComponent(relativePath), pages: pdf.pages, title: pdf.title, author: pdf.author,
        forbidsCopying: pdf.forbidsCopying ?? false, openPassword: pdf.openPassword)
    }
  case "write-scans":
    let specification = try JSONDecoder().decode(
      [String: [ScannedPageSpecification]].self, from: FileHandle.standardInput.readToEnd() ?? Data())
    for (relativePath, pages) in specification {
      try writeScannedPDF(folder.appendingPathComponent(relativePath), pages: pages)
    }
  case "scan-pages":
    let final = try store.scan(reader: reader)
    print("\(final.parsed) \(final.pagesRecognized)")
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
