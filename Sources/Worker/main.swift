import AppKit
import Compression
import CryptoKit
import Foundation
import PDFKit
import Vision

let maxPageCount = 5000
let maxTextBytes = 24 << 20
/// PDFKit keeps every page it has read, so a long document is reopened after this many pages.
let pagesPerOpenedDocument = 100
/// Sections of formats without fixed pages stay near the size of a printed page.
let sectionCharacterLimit = 3000

/// Document content is untrusted: no child processes, file writes or core dumps.
/// Text recognition sees only page pixels, never the document, and Vision needs its temporary files.
func restrictProcess(allowsFileWrites: Bool = false) {
  signal(SIGXFSZ, SIG_IGN)
  var limits = [(RLIMIT_NPROC, 0), (RLIMIT_CORE, 0), (RLIMIT_CPU, 120)]
  if !allowsFileWrites { limits.append((RLIMIT_FSIZE, 0)) }
  for (resource, value) in limits {
    var limit = rlimit(rlim_cur: rlim_t(value), rlim_max: rlim_t(value))
    guard setrlimit(resource, &limit) == 0 else { exit(3) }
  }
}

func sha256Hex(_ bytes: Data) -> String {
  SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

func printable(_ value: String, limit: Int = 240) -> String {
  String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(limit))
    .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Standard input without loading it: a mapped file does not count towards the reader's memory limit.
func documentBytes() -> Data? {
  var info = stat()
  guard fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
    let mapped = mmap(nil, Int(info.st_size), PROT_READ, MAP_PRIVATE, STDIN_FILENO, 0), mapped != MAP_FAILED
  else { return try? FileHandle.standardInput.readToEnd() }
  return Data(bytesNoCopy: mapped, count: Int(info.st_size), deallocator: .none)
}

func extractPDF(_ bytes: Data) -> Extraction {
  guard var document = PDFDocument(data: bytes) else { return Extraction(warning: "Unreadable PDF") }
  guard !document.isLocked else { return Extraction(warning: lockedWarning) }
  guard document.pageCount > 0, document.pageCount <= maxPageCount else {
    return Extraction(warning: "Unsupported page count")
  }
  func metadata(_ attribute: PDFDocumentAttribute) -> String {
    printable(document.documentAttributes?[attribute] as? String ?? "")
  }
  let isCopyRestricted = !document.allowsCopying
  let title = metadata(.titleAttribute), author = metadata(.authorAttribute)
  let pageCount = document.pageCount
  var pages = [String]()
  var pageLabels = [String]()
  var pagesToRecognize = [Int]()
  var totalTextBytes = 0
  for pageIndex in 0..<pageCount {
    if pageIndex > 0 && pageIndex % pagesPerOpenedDocument == 0 {
      guard let reopened = autoreleasepool(invoking: { PDFDocument(data: bytes) }), reopened.pageCount == pageCount
      else { return Extraction(warning: "Unreadable PDF") }
      document = reopened
    }
    var text = autoreleasepool {
      (document.page(at: pageIndex)?.string ?? "").replacingOccurrences(of: "\0", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if hasBrokenText(text) { text = "" }
    if usefulCharacterCount(text) < minimumPageCharacters || mayHaveMisreadLetterPairs(text) {
      pagesToRecognize.append(pageIndex + 1)
    }
    totalTextBytes += text.utf8.count
    guard totalTextBytes <= maxTextBytes else { return Extraction(warning: "Text limit exceeded") }
    pages.append(text)
    // PDFKit reports the physical number when the PDF defines no labels; keep only real labels.
    let label = autoreleasepool { document.page(at: pageIndex)?.label ?? "" }
    pageLabels.append(label == String(pageIndex + 1) ? "" : String(label.prefix(32)))
  }
  return Extraction(
    pages: pages, pageLabels: pageLabels, embeddedTitle: title, embeddedAuthor: author,
    pagesToRecognize: pagesToRecognize, isCopyRestricted: isCopyRestricted)
}

/// Fonts without a character map give private-use or replacement characters instead of words.
func hasBrokenText(_ text: String) -> Bool {
  let scalars = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
  let broken = scalars.filter { $0.value == 0xFFFD || (0xE000...0xF8FF).contains($0.value) }
  return !scalars.isEmpty && broken.count * 10 > scalars.count * 3
}

func isHan(_ scalar: Unicode.Scalar) -> Bool {
  (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
}

/// Grey pixels at about 300 dpi, capped so a poster-sized page stays within the reader's memory limit.
func grayPixels(of page: PDFPage) -> (width: Int, height: Int, pixels: Data)? {
  var size = page.bounds(for: .mediaBox).size
  if page.rotation % 180 != 0 { size = NSSize(width: size.height, height: size.width) }
  guard size.width > 0, size.height > 0 else { return nil }
  let scale = min(CGFloat(maxPageImageSide) / max(size.width, size.height), 300.0 / 72)
  let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
  guard
    let image = page.thumbnail(of: NSSize(width: width, height: height), for: .mediaBox)
      .cgImage(forProposedRect: nil, context: nil, hints: nil),
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
  else { return nil }
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  guard let bytes = context.data else { return nil }
  return (width, height, Data(bytes: bytes, count: width * height))
}

func littleEndianBytes(_ value: Int) -> Data {
  withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
}

/// Throws when macOS cannot recognize text at the moment; a page without text gives an empty string.
func recognizeText(in image: CGImage, languages: [String]) throws -> String {
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.usesLanguageCorrection = true
  request.recognitionLanguages = languages
  try VNImageRequestHandler(cgImage: image).perform([request])
  return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

/// The Chinese model also reads English and mixed pages, but pure English reads better with its own model.
func recognizeText(on image: CGImage) throws -> String {
  let mixed = try recognizeText(in: image, languages: ["zh-Hant", "zh-Hans", "en-US"])
  let hanCount = mixed.unicodeScalars.filter(isHan).count
  guard usefulCharacterCount(mixed) > 0, hanCount * 20 < usefulCharacterCount(mixed) else { return mixed }
  return (try? recognizeText(in: image, languages: ["en-US"])) ?? mixed
}

/// Writes the document's SHA-256, then each page as page, width and height (UInt32 little-endian) and its pixels.
func renderPDFPages(_ bytes: Data, pageNumbers: [Int]) -> Bool {
  guard let document = PDFDocument(data: bytes), !document.isLocked,
    !pageNumbers.isEmpty, pageNumbers.count <= maxPagesPerRecognition,
    pageNumbers.allSatisfy({ (1...min(document.pageCount, maxPageCount)).contains($0) })
  else { return false }
  FileHandle.standardOutput.write(Data(sha256Hex(bytes).utf8))
  for pageNumber in pageNumbers {
    autoreleasepool {
      let rendered = document.page(at: pageNumber - 1).flatMap(grayPixels(of:))
      FileHandle.standardOutput.write(
        littleEndianBytes(pageNumber) + littleEndianBytes(rendered?.width ?? 0)
          + littleEndianBytes(rendered?.height ?? 0))
      if let rendered { FileHandle.standardOutput.write(rendered.pixels) }
    }
  }
  return true
}

func readExactly(_ count: Int) -> Data? {
  var data = Data()
  while data.count < count {
    guard let chunk = try? FileHandle.standardInput.read(upToCount: count - data.count), !chunk.isEmpty else {
      return nil
    }
    data.append(chunk)
  }
  return data
}

/// Reads what renderPDFPages wrote. Never sees the document itself.
func recognizeRenderedPages() -> Recognition {
  guard let sha256 = readExactly(64).map({ String(decoding: $0, as: UTF8.self) }),
    sha256.allSatisfy(\.isHexDigit)
  else { return Recognition(warning: "Reader stopped") }
  var recognition = Recognition(sha256: sha256)
  while let header = try? FileHandle.standardInput.read(upToCount: 12), !header.isEmpty {
    let values = header.count == 12
      ? (0..<3).map { index in Int(header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self).littleEndian }) }
      : []
    guard values.count == 3, recognition.pages.count < maxPagesPerRecognition,
      (1...maxPageCount).contains(values[0]), values[1] <= maxPageImageSide, values[2] <= maxPageImageSide
    else { return Recognition(warning: "Invalid pages") }
    let (pageNumber, width, height) = (values[0], values[1], values[2])
    var text: String? = ""
    if width > 0 && height > 0 {
      guard let pixels = readExactly(width * height) else { return Recognition(warning: "Reader stopped") }
      text = autoreleasepool {
        guard let provider = CGDataProvider(data: pixels as CFData),
          let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return "" }
        return try? recognizeText(on: image)
      }
    }
    if let text {
      recognition.pages.append(RecognizedPage(page: pageNumber, text: String(text.prefix(maxRecognizedPageCharacters))))
    }
  }
  return recognition
}

/// A chapter or document body; each of its sections keeps the chapter title as its label.
struct TextPart {
  let heading: String
  let paragraphs: [String]
}

func sectioned(_ parts: [TextPart], title: String = "", author: String = "", publisher: String = "", date: String = "") -> Extraction {
  var pages = [String]()
  var labels = [String]()
  var totalTextBytes = 0
  for part in parts {
    var current = ""
    func finishSection() {
      guard !current.isEmpty else { return }
      pages.append(current)
      labels.append(String(part.heading.prefix(80)))
      current = ""
    }
    for paragraph in part.paragraphs {
      totalTextBytes += paragraph.utf8.count
      guard totalTextBytes <= maxTextBytes else { return Extraction(warning: "Text limit exceeded") }
      if !current.isEmpty && current.count + paragraph.count > sectionCharacterLimit { finishSection() }
      current += current.isEmpty ? paragraph : "\n" + paragraph
    }
    finishSection()
  }
  guard pages.count <= maxPageCount * 4 else { return Extraction(warning: "Text limit exceeded") }
  guard !pages.isEmpty else { return Extraction(warning: "No text found") }
  return Extraction(
    pages: pages, pageLabels: labels, embeddedTitle: printable(title), embeddedAuthor: printable(author),
    embeddedPublisher: printable(publisher), embeddedDate: printable(date))
}

func paragraphs(of text: String) -> [String] {
  text.replacingOccurrences(of: "\0", with: " ").components(separatedBy: .newlines)
    .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    .filter { !$0.isEmpty }
}

/// Word, RTF and OpenDocument go through the system converters, inside this restricted process.
func extractWithTextSystem(_ bytes: Data, as type: NSAttributedString.DocumentType) -> Extraction {
  var attributes: NSDictionary?
  guard
    let document = try? NSAttributedString(
      data: bytes, options: [.documentType: type], documentAttributes: &attributes)
  else { return Extraction(warning: "Unreadable document") }
  let info = attributes as? [NSAttributedString.DocumentAttributeKey: Any] ?? [:]
  return sectioned(
    [TextPart(heading: "", paragraphs: paragraphs(of: document.string))],
    title: info[.title] as? String ?? "", author: info[.author] as? String ?? "")
}

func extractPlainText(_ bytes: Data) -> Extraction {
  let text = String(data: bytes, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)
  return sectioned([TextPart(heading: "", paragraphs: paragraphs(of: text))])
}

struct ArchiveError: Error {}

/// Reads entries of a ZIP container such as EPUB in memory. Nothing is written to disk.
struct ZipArchive {
  private struct Entry {
    let method: UInt16
    let compressedSize: Int
    let size: Int
    let headerOffset: Int
  }

  static let maxEntries = 20_000
  static let maxEntryBytes = 64 << 20
  private let bytes: Data
  private var entries = [String: Entry]()
  private var inflatedBytes = 0

  init(_ bytes: Data) throws {
    self.bytes = bytes
    guard let end = Self.endOfCentralDirectory(in: bytes) else { throw ArchiveError() }
    let count = Int(bytes.littleEndian(UInt16.self, at: end + 10))
    var offset = Int(bytes.littleEndian(UInt32.self, at: end + 16))
    guard count <= Self.maxEntries else { throw ArchiveError() }
    for _ in 0..<count {
      guard offset + 46 <= bytes.count, bytes.littleEndian(UInt32.self, at: offset) == 0x0201_4b50 else {
        throw ArchiveError()
      }
      let nameLength = Int(bytes.littleEndian(UInt16.self, at: offset + 28))
      let extraLength = Int(bytes.littleEndian(UInt16.self, at: offset + 30))
      let commentLength = Int(bytes.littleEndian(UInt16.self, at: offset + 32))
      let nameStart = bytes.startIndex + offset + 46
      guard offset + 46 + nameLength <= bytes.count else { throw ArchiveError() }
      let name = String(decoding: bytes[nameStart..<(nameStart + nameLength)], as: UTF8.self)
      entries[name] = Entry(
        method: bytes.littleEndian(UInt16.self, at: offset + 10),
        compressedSize: Int(bytes.littleEndian(UInt32.self, at: offset + 20)),
        size: Int(bytes.littleEndian(UInt32.self, at: offset + 24)),
        headerOffset: Int(bytes.littleEndian(UInt32.self, at: offset + 42)))
      offset += 46 + nameLength + extraLength + commentLength
    }
  }

  private static func endOfCentralDirectory(in bytes: Data) -> Int? {
    guard bytes.count >= 22 else { return nil }
    let earliest = max(0, bytes.count - 22 - 65_535)
    var offset = bytes.count - 22
    while offset >= earliest {
      if bytes.littleEndian(UInt32.self, at: offset) == 0x0605_4b50 { return offset }
      offset -= 1
    }
    return nil
  }

  func contains(_ name: String) -> Bool { entries[name] != nil }

  mutating func contents(of name: String) throws -> Data {
    guard let entry = entries[name], entry.size <= Self.maxEntryBytes,
      inflatedBytes + entry.size <= maxTextBytes * 8,
      bytes.littleEndian(UInt32.self, at: entry.headerOffset) == 0x0403_4b50
    else { throw ArchiveError() }
    let nameLength = Int(bytes.littleEndian(UInt16.self, at: entry.headerOffset + 26))
    let extraLength = Int(bytes.littleEndian(UInt16.self, at: entry.headerOffset + 28))
    let start = entry.headerOffset + 30 + nameLength + extraLength
    guard start + entry.compressedSize <= bytes.count else { throw ArchiveError() }
    let stored = Data(bytes[(bytes.startIndex + start)..<(bytes.startIndex + start + entry.compressedSize)])
    inflatedBytes += entry.size
    switch entry.method {
    case 0:
      guard stored.count == entry.size else { throw ArchiveError() }
      return stored
    case 8:
      guard entry.size > 0, !stored.isEmpty else { return Data() }
      var inflated = Data(count: entry.size)
      let written = inflated.withUnsafeMutableBytes { output in
        stored.withUnsafeBytes { input in
          compression_decode_buffer(
            output.bindMemory(to: UInt8.self).baseAddress!, entry.size,
            input.bindMemory(to: UInt8.self).baseAddress!, stored.count, nil, COMPRESSION_ZLIB)
        }
      }
      guard written == entry.size else { throw ArchiveError() }
      return inflated
    default:
      throw ArchiveError()
    }
  }
}

extension Data {
  func littleEndian<Value: FixedWidthInteger>(_ type: Value.Type, at offset: Int) -> Value {
    guard offset >= 0, offset + MemoryLayout<Value>.size <= count else { return 0 }
    var value = Value.zero
    for byteIndex in (0..<MemoryLayout<Value>.size).reversed() {
      value = value << 8 | Value(self[startIndex + offset + byteIndex])
    }
    return value
  }
}

private let patternOptions: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]

func firstMatch(_ pattern: String, in text: String) -> String? {
  guard let expression = try? NSRegularExpression(pattern: pattern, options: patternOptions),
    let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
    match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text)
  else { return nil }
  return String(text[range])
}

func allMatches(_ pattern: String, in text: String) -> [String] {
  guard let expression = try? NSRegularExpression(pattern: pattern, options: patternOptions) else { return [] }
  return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
    Range($0.range(at: $0.numberOfRanges > 1 ? 1 : 0), in: text).map { String(text[$0]) }
  }
}

func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
  guard let expression = try? NSRegularExpression(pattern: pattern, options: patternOptions) else { return text }
  return expression.stringByReplacingMatches(
    in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
}

func attribute(_ name: String, of tag: String) -> String? {
  firstMatch("\\b\(name)\\s*=\\s*\"([^\"]*)\"", in: tag) ?? firstMatch("\\b\(name)\\s*=\\s*'([^']*)'", in: tag)
}

func decodingEntities(_ text: String) -> String {
  let named = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—",
    "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
  ]
  guard let expression = try? NSRegularExpression(pattern: "&(#x?[0-9a-fA-F]+|[a-zA-Z]+);") else { return text }
  var result = ""
  var cursor = text.startIndex
  for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
    guard let whole = Range(match.range, in: text), let body = Range(match.range(at: 1), in: text) else {
      continue
    }
    result += text[cursor..<whole.lowerBound]
    let entity = String(text[body])
    let code =
      entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16)
      : entity.hasPrefix("#") ? UInt32(entity.dropFirst()) : nil
    if let code, let scalar = Unicode.Scalar(code) {
      result.unicodeScalars.append(scalar)
    } else {
      result += named[entity] ?? String(text[whole])
    }
    cursor = whole.upperBound
  }
  return result + text[cursor...]
}

/// Plain text of an XHTML chapter and its first heading. Markup is only stripped, never interpreted.
func chapterText(_ markup: String) -> TextPart {
  var body = replacing("<head\\b.*?</head>", in: markup, with: " ")
  body = replacing("<(script|style)\\b.*?</\\1>", in: body, with: " ")
  let heading =
    firstMatch("<h[1-3]\\b[^>]*>(.*?)</h[1-3]>", in: body).map {
      decodingEntities(replacing("<[^>]+>", in: $0, with: " ")).split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
    } ?? ""
  body = replacing(
    "</?(p|div|h[1-6]|li|br|tr|blockquote|section|article|dd|dt|pre|ul|ol|table|figcaption)\\b[^>]*>",
    in: body, with: "\n")
  body = replacing("<[^>]+>", in: body, with: " ")
  return TextPart(heading: heading, paragraphs: paragraphs(of: decodingEntities(body)))
}

func resolvedPath(_ href: String, relativeTo folder: String) -> String {
  let withoutFragment = href.components(separatedBy: "#").first ?? href
  let decoded = withoutFragment.removingPercentEncoding ?? withoutFragment
  var components = folder.split(separator: "/").map(String.init)
  for component in decoded.split(separator: "/").map(String.init) {
    if component == ".." {
      _ = components.popLast()
    } else if component != "." {
      components.append(component)
    }
  }
  return components.joined(separator: "/")
}

/// Font obfuscation is allowed in EPUB; any other encryption means the book is copy-protected.
func isCopyProtected(_ archive: inout ZipArchive) -> Bool {
  if archive.contains("META-INF/rights.xml") { return true }
  guard archive.contains("META-INF/encryption.xml") else { return false }
  guard let encryption = try? archive.contents(of: "META-INF/encryption.xml") else { return true }
  let fontObfuscation = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
  return allMatches("(<(?:\\w+:)?EncryptionMethod\\b[^>]*>)", in: String(decoding: encryption, as: UTF8.self))
    .contains { !fontObfuscation.contains(attribute("Algorithm", of: $0) ?? "") }
}

func extractEPUB(_ bytes: Data) -> Extraction {
  guard var archive = try? ZipArchive(bytes) else { return Extraction(warning: "Unreadable EPUB") }
  if isCopyProtected(&archive) { return Extraction(warning: lockedWarning) }
  guard let container = try? archive.contents(of: "META-INF/container.xml"),
    let packagePath = firstMatch(
      "<rootfile\\b[^>]*full-path\\s*=\\s*\"([^\"]+)\"", in: String(decoding: container, as: UTF8.self)),
    let packageData = try? archive.contents(of: packagePath)
  else { return Extraction(warning: "Unreadable EPUB") }
  let package = String(decoding: packageData, as: UTF8.self)
  let packageFolder = (packagePath as NSString).deletingLastPathComponent
  var manifest = [String: String]()
  for item in allMatches("(<(?:\\w+:)?item\\b[^>]*>)", in: package) {
    if let identifier = attribute("id", of: item), let href = attribute("href", of: item) {
      manifest[identifier] = resolvedPath(href, relativeTo: packageFolder)
    }
  }
  var parts = [TextPart]()
  for itemReference in allMatches("(<(?:\\w+:)?itemref\\b[^>]*>)", in: package) {
    guard let identifier = attribute("idref", of: itemReference), let path = manifest[identifier],
      let chapter = try? archive.contents(of: path)
    else { continue }
    parts.append(chapterText(String(decoding: chapter, as: UTF8.self)))
  }
  let title = firstMatch("<dc:title\\b[^>]*>(.*?)</dc:title>", in: package).map(decodingEntities) ?? ""
  let authors = allMatches("<dc:creator\\b[^>]*>(.*?)</dc:creator>", in: package).map(decodingEntities)
  let publisher = firstMatch("<dc:publisher\\b[^>]*>(.*?)</dc:publisher>", in: package).map(decodingEntities) ?? ""
  // Conversion tools add dates of their own, marked with another event.
  let date = firstMatch("<dc:date(?![^>]*event=[\"'](?!publication|original))[^>]*>(.*?)</dc:date>", in: package) ?? ""
  return sectioned(parts, title: title, author: authors.joined(separator: "; "), publisher: publisher, date: date)
}

/// Reads the document from standard input, an already opened read-only descriptor.
func extractDocument(format: DocumentFormat) -> Extraction {
  guard let bytes = documentBytes(), !bytes.isEmpty else {
    return Extraction(warning: "Unreadable document")
  }
  var extraction: Extraction
  switch format {
  case .pdf: extraction = extractPDF(bytes)
  case .epub: extraction = extractEPUB(bytes)
  case .docx: extraction = extractWithTextSystem(bytes, as: .officeOpenXML)
  case .doc: extraction = extractWithTextSystem(bytes, as: .docFormat)
  case .rtf: extraction = extractWithTextSystem(bytes, as: .rtf)
  case .odt: extraction = extractWithTextSystem(bytes, as: .openDocument)
  case .txt: extraction = extractPlainText(bytes)
  }
  if !extraction.pages.isEmpty { extraction.sha256 = sha256Hex(bytes) }
  return extraction
}

let arguments = Array(CommandLine.arguments.dropFirst())
restrictProcess(allowsFileWrites: arguments.first == recognizeCommand)
if arguments.first == renderCommand {
  let pageNumbers = (arguments.dropFirst().first ?? "").split(separator: ",").compactMap { Int($0) }
  let bytes = documentBytes() ?? Data()
  exit(renderPDFPages(bytes, pageNumbers: pageNumbers) ? 0 : 1)
} else if arguments.first == recognizeCommand {
  FileHandle.standardOutput.write(try JSONEncoder().encode(recognizeRenderedPages()))
} else {
  let format = arguments.first.flatMap(DocumentFormat.init(rawValue:)) ?? .pdf
  FileHandle.standardOutput.write(try JSONEncoder().encode(extractDocument(format: format)))
}
