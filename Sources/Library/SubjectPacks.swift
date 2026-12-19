import Foundation

/// A field's standard citation form, found on pages and matched by overlapping range.
/// Packs are data: each picks one parser from a fixed set, so a new subject never adds code paths.
struct SubjectPack {
  let id: String
  let name: String
  let chineseName: String
  /// What the switch does, in words for someone who has never heard of a citation format.
  let switchTitle: String
  let chineseSwitchTitle: String
  let explanation: String
  let chineseExplanation: String
  let examplesForChatGPT: String
  /// Optional packs stay off until switched on, so a general library gets no false matches.
  let isAlwaysOn: Bool
  let parser: ReferenceParser
}

enum ReferenceParser {
  case chapterAndVerse(ChapterAndVerseParser)
  case identifiers
}

/// One citation. Range positions are pack-specific numbers, such as chapter * 1000 + verse.
struct SubjectReference {
  let pack: String
  let work: String
  let firstPosition: Int
  let lastPosition: Int
  let citedAs: String
  let location: Range<String.Index>
  let label: String
}

let subjectPacks = [identifierPack, biblePack]
let optionalSubjectPacks = subjectPacks.filter { !$0.isAlwaysOn }

private let maxCitationsPerPage = 300
private let maxReferencesPerQuery = 5

extension SubjectPack {
  func references(in text: String, isQuery: Bool) -> [SubjectReference] {
    switch parser {
    case .chapterAndVerse(let chapterAndVerse): chapterAndVerse.references(in: text, isQuery: isQuery, pack: id)
    case .identifiers: identifierReferences(in: text, isQuery: isQuery, pack: id)
    }
  }
}

/// Splits a query into references from the given packs and the remaining keywords.
func subjectReferences(inQuery query: String, packs: [SubjectPack]) -> (
  references: [SubjectReference], remainder: String
) {
  var found = [SubjectReference]()
  for pack in packs {
    for reference in pack.references(in: query, isQuery: true)
    where !found.contains(where: { $0.location.overlaps(reference.location) }) {
      found.append(reference)
    }
  }
  var remainder = query
  for reference in found.sorted(by: { $0.location.lowerBound > $1.location.lowerBound }) {
    remainder.replaceSubrange(reference.location, with: " ")
  }
  return (Array(found.prefix(maxReferencesPerQuery)), remainder)
}

extension Store {
  func enabledSubjectPacks() throws -> [SubjectPack] {
    let switchedOn = Set(try value(for: switchedOnPacksKey).split(separator: ",").map(String.init))
    return subjectPacks.filter { $0.isAlwaysOn || switchedOn.contains($0.id) }
  }

  /// Caller holds a transaction.
  func addSubjectCitations(in text: String, textID: String, packs: [SubjectPack]) throws {
    var seen = Set<String>()
    let citations = packs.lazy.flatMap { $0.references(in: text, isQuery: false) }.prefix(maxCitationsPerPage)
    for citation in citations {
      let key = "\(citation.pack) \(citation.work) \(citation.firstPosition) \(citation.lastPosition)"
      guard seen.insert(key).inserted else { continue }
      try run(
        "INSERT INTO subject_citations VALUES(CAST(?1 AS INTEGER),?2,?3,CAST(?4 AS INTEGER),CAST(?5 AS INTEGER),?6)",
        [textID, citation.pack, citation.work, String(citation.firstPosition), String(citation.lastPosition),
         String(citation.citedAs.prefix(60))])
    }
  }

  func savedPageCount() throws -> Int {
    Int(try run("SELECT count(*) FROM page_texts").first?.first ?? "") ?? 0
  }

  /// Reads the saved page text again, never the files. Turning a pack off forgets its citations.
  func switchSubjectPack(_ packID: String, on switchingOn: Bool) throws {
    guard let pack = optionalSubjectPacks.first(where: { $0.id == packID }) else {
      throw LibraryError(.unexpected, detail: "Unknown subject pack")
    }
    guard let lock = IndexLock(waitingUpTo: 10) else { throw LibraryError(.indexBusy) }
    try withExtendedLifetime(lock) {
      try transaction {
        var switchedOn = Set(try enabledSubjectPacks().filter { !$0.isAlwaysOn }.map(\.id))
        if switchingOn { switchedOn.insert(packID) } else { switchedOn.remove(packID) }
        try setValue(switchedOn.sorted().joined(separator: ","), for: switchedOnPacksKey)
        try run("DELETE FROM subject_citations WHERE pack=?", [packID])
        guard switchingOn else { return }
        var lastTextID = "0"
        while true {
          let batch = try run(
            "SELECT rowid, body FROM text_search WHERE rowid>CAST(? AS INTEGER) ORDER BY rowid LIMIT 500",
            [lastTextID])
          guard let last = batch.last else { break }
          for row in batch { try addSubjectCitations(in: row[1], textID: row[0], packs: [pack]) }
          lastTextID = last[0]
        }
      }
    }
  }
}
