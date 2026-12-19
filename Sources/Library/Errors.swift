import Foundation
import SQLite3

/// Stable codes a researcher can read out; each is explained in docs/maintainers/error-codes.md.
enum ErrorCode: String, Sendable, CaseIterable {
  case cannotProtectData = "SR-101"
  case cannotOpenIndex = "SR-102"
  case databaseFailed = "SR-103"
  case indexBusy = "SR-104"
  case updateUnfinished = "SR-105"
  case cannotRemoveData = "SR-106"
  case noFolder = "SR-201"
  case folderUnavailable = "SR-202"
  case folderNotAllowed = "SR-203"
  case diskAlmostFull = "SR-301"
  case sourceChanged = "SR-401"
  case invalidSourceID = "SR-402"
  case pageUnavailable = "SR-403"
  case cannotOpenFile = "SR-404"
  case invalidSearch = "SR-501"
  case unknownReference = "SR-502"
  case subjectSearchOff = "SR-503"
  case invalidToolRequest = "SR-601"
  case connectorNotResponding = "SR-701"
  case unexpected = "SR-900"

  /// English wording for ChatGPT and the command line. The window uses its own plain wording.
  var defaultMessage: String {
    switch self {
    case .cannotProtectData: "Smart Researcher cannot protect its data folder."
    case .cannotOpenIndex: "The library is not set up yet. Open Smart Researcher and choose your academic folder."
    case .databaseFailed:
      "The library index could not be read. In Smart Researcher choose Library › Read All Files Again."
    case .indexBusy: "Smart Researcher is still checking files. Try again in a moment."
    case .updateUnfinished: "Open Smart Researcher once to finish updating the library."
    case .cannotRemoveData: "Smart Researcher could not remove its saved data."
    case .noFolder: "Choose an available academic folder in Smart Researcher first."
    case .folderUnavailable:
      "The academic folder is unavailable or was replaced. Reconnect the drive or choose the folder again."
    case .folderNotAllowed: "Choose a dedicated academic folder."
    case .diskAlmostFull:
      "Indexing paused because this Mac has less than 1 GB free. Free up space and reading continues by itself."
    case .sourceChanged:
      "The file changed or is unavailable. In Smart Researcher choose Check for New Files, then search again."
    case .invalidSourceID: "Invalid source ID."
    case .pageUnavailable: "Source changed, page unavailable or no selectable text. Search again."
    case .cannotOpenFile: "The file could not be opened."
    case .invalidSearch: "Use one to twenty keywords or a reference such as a DOI."
    case .unknownReference: "Unrecognized reference."
    case .subjectSearchOff: "This kind of reference search is off. Turn it on in Smart Researcher: Library › Advanced options."
    case .invalidToolRequest: "Unknown tool or invalid fields."
    case .connectorNotResponding: "The ChatGPT connector inside Smart Researcher did not respond."
    case .unexpected: "Something unexpected went wrong."
    }
  }
}

struct LibraryError: LocalizedError, Sendable {
  let code: ErrorCode
  let message: String
  /// Technical cause for the developer. May contain file names, so it is never logged publicly.
  let detail: String
  let sqliteCode: Int32

  init(_ code: ErrorCode, _ message: String? = nil, detail: String = "", sqliteCode: Int32 = 0) {
    self.code = code
    self.message = message ?? code.defaultMessage
    self.detail = detail
    self.sqliteCode = sqliteCode
  }

  var errorDescription: String? { "\(message) (\(code.rawValue))" }
  var isCorruptIndex: Bool { sqliteCode == SQLITE_CORRUPT || sqliteCode == SQLITE_NOTADB }

  /// Anything that is not already a LibraryError is a bug or an OS failure we did not anticipate.
  static func wrapping(_ error: Error) -> LibraryError {
    error as? LibraryError ?? LibraryError(.unexpected, detail: String(describing: error))
  }
}
