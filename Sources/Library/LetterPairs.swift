import Foundation

// Some PDF fonts draw a letter pair such as "ti" or "tt" as one glyph and give it an unrelated
// character, so "Continuity" is stored as "ConXnuity". Only the page image shows the real letters.

/// A capital or digit between lowercase letters: a misread letter pair, or a real name such as GitHub.
private func oddCharacterOffsets(in word: [Character]) -> [Int] {
  guard word.count >= 3 else { return [] }
  return (1..<(word.count - 1)).filter { offset in
    let character = word[offset]
    return character.isASCII && (character.isUppercase || character.isNumber)
      && isLowercaseASCIILetter(word[offset - 1]) && isLowercaseASCIILetter(word[offset + 1])
  }
}

private func isLowercaseASCIILetter(_ character: Character) -> Bool {
  character.isASCII && character.isLowercase
}

/// Runs of ASCII letters and digits.
private func wordRanges(in text: String) -> [Range<String.Index>] {
  var ranges = [Range<String.Index>]()
  var currentWordStart: String.Index?
  for index in text.indices {
    let isWordCharacter = text[index].isASCII && (text[index].isLetter || text[index].isNumber)
    if isWordCharacter, currentWordStart == nil { currentWordStart = index }
    if !isWordCharacter, let wordStart = currentWordStart {
      ranges.append(wordStart..<index)
      currentWordStart = nil
    }
  }
  if let currentWordStart { ranges.append(currentWordStart..<text.endIndex) }
  return ranges
}

func mayHaveMisreadLetterPairs(_ text: String) -> Bool {
  wordRanges(in: text).contains { !oddCharacterOffsets(in: Array(text[$0])).isEmpty }
}

/// The page's own text with each odd character replaced by the letters the page image shows there.
/// Words the image does not confirm, or confirms as written, are kept as they are.
func correctingLetterPairs(in text: String, recognizedText: String) -> String {
  let recognizedWords = Set(
    recognizedText.lowercased().split(whereSeparator: { !($0.isASCII && $0.isLetter) }).map(String.init))
  var corrected = ""
  var copiedUpTo = text.startIndex
  for range in wordRanges(in: text) {
    let word = Array(text[range])
    let offsets = oddCharacterOffsets(in: word)
    guard !offsets.isEmpty, let spelling = confirmedSpelling(of: word, oddOffsets: offsets, in: recognizedWords)
    else { continue }
    corrected += text[copiedUpTo..<range.lowerBound] + spelling
    copiedUpTo = range.upperBound
  }
  return corrected + text[copiedUpTo...]
}

/// Nil unless exactly one recognized word fits, with one to three letters at each odd character.
private func confirmedSpelling(of word: [Character], oddOffsets: [Int], in recognizedWords: Set<String>) -> String? {
  let pattern = word.indices.map { offset in
    oddOffsets.contains(offset)
      ? "([a-z]{1,3})" : NSRegularExpression.escapedPattern(for: String(word[offset]).lowercased())
  }.joined()
  guard let expression = try? NSRegularExpression(pattern: "^" + pattern + "$") else { return nil }
  let maximumLength = word.count + 2 * oddOffsets.count
  var spellings = Set<String>()
  for candidate in recognizedWords where (word.count...maximumLength).contains(candidate.count) {
    let range = NSRange(candidate.startIndex..., in: candidate)
    guard let match = expression.firstMatch(in: candidate, range: range) else { continue }
    var spelling = ""
    var group = 1
    for (offset, character) in word.enumerated() {
      guard oddOffsets.contains(offset) else {
        spelling.append(character)
        continue
      }
      let letters = (candidate as NSString).substring(with: match.range(at: group))
      spelling += letters == String(character).lowercased() ? String(character) : letters
      group += 1
    }
    spellings.insert(spelling)
  }
  guard spellings.count == 1, let spelling = spellings.first, spelling != String(word) else { return nil }
  return spelling
}
