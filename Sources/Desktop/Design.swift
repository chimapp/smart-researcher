import SwiftUI

struct Localizer {
  let useChinese: Bool
  func callAsFunction(_ english: String, _ chinese: String) -> String { useChinese ? chinese : english }
}

enum Palette {
  static let accent = Color(red: 0.1, green: 0.47, blue: 0.37)
  static let page = Color(nsColor: .underPageBackgroundColor).opacity(0.42)
  static let card = Color(nsColor: .controlBackgroundColor)
  static let warning = Color.orange
}

struct Card<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 12) { content }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
  }
}

/// Compact rows in one card, for lists that can be long.
struct RowList<Item: Identifiable, Row: View>: View {
  let items: [Item]
  @ViewBuilder let row: (Item) -> Row

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { position, item in
        if position > 0 { Divider().padding(.leading, 14) }
        row(item)
      }
    }
    .background(Palette.card)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
  }
}

struct RowButtonStyle: ButtonStyle {
  var verticalPadding: CGFloat = 9
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .multilineTextAlignment(.leading)
      .padding(.horizontal, 14).padding(.vertical, verticalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(configuration.isPressed ? 0.09 : isHovered ? 0.04 : 0))
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
      .modifier(KeyboardFocusRing(cornerRadius: 0, isInside: true))
  }
}

struct StepRow<Action: View>: View {
  let number: Int
  let title: String
  let detail: String
  let isDone: Bool
  @ViewBuilder let action: Action

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      ZStack {
        Circle().fill(isDone ? Palette.accent : Color.primary.opacity(0.08))
        if isDone {
          Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
        } else {
          Text("\(number)").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
        }
      }.frame(width: 30, height: 30)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.headline)
        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 12)
      action
    }
  }
}

/// Reader warnings are technical; the window shows what they mean for the researcher.
func plainReason(for warning: String, _ text: Localizer) -> String {
  switch warning {
  case noTextWarning:
    text("Scanned pages only, no text to search", "只有掃描圖片，沒有可搜尋的文字")
  case lockedWarning:
    text("Protected by the publisher", "受出版商保護")
  case notDownloadedWarning:
    text("Not downloaded to this Mac", "尚未下載到這部 Mac")
  case unreadableWarning:
    text("Can't be opened", "無法開啟")
  case kindleWarning:
    text("Kindle book, can't be read", "Kindle 電子書，無法讀取")
  case googleDocsWarning:
    text("Google Docs link: download it as a Word file", "Google 文件連結：請下載為 Word 檔")
  case pagesWarning:
    text("Pages file: export it as a Word file", "Pages 檔案：請匯出為 Word 檔")
  case "No text found":
    text("No text to search", "沒有可搜尋的文字")
  case "File exceeds 1 GB", "File exceeds 256 MB", "Unsupported page count", "Text limit exceeded", "File needs too much memory",
    "Reader output too large":
    text("Too large to read", "檔案太大，無法讀取")
  case "Reader timed out":
    text("Took too long to read", "讀取時間過長")
  case let message where message.hasSuffix("pages without text"):
    text("Some pages are scanned images", "部分頁面是掃描圖片")
  default:
    text("Can't be opened", "無法開啟")
  }
}

/// Custom button styles lose the system focus ring, which keyboard users need to see where Tab went.
private struct KeyboardFocusRing: ViewModifier {
  @Environment(\.isFocused) private var isFocused
  var cornerRadius: CGFloat
  /// For rows inside a clipped list, where a ring around the outside would be cut off.
  var isInside = false

  func body(content: Content) -> some View {
    content.overlay(
      RoundedRectangle(cornerRadius: cornerRadius + 3)
        .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
        .padding(isInside ? 2 : -3)
        .opacity(isFocused ? 1 : 0))
  }
}

/// Custom styles keep the main action green even when the window is not focused.
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.medium)).foregroundStyle(.white)
      .padding(.horizontal, 14).padding(.vertical, 7)
      .background(
        Palette.accent.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35),
        in: RoundedRectangle(cornerRadius: 8))
      .contentShape(RoundedRectangle(cornerRadius: 8))
      .modifier(KeyboardFocusRing(cornerRadius: 8))
  }
}

struct SecondaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(.medium)).foregroundStyle(isEnabled ? Color.primary : Color.secondary)
      .padding(.horizontal, 14).padding(.vertical, 7)
      .background(
        Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(RoundedRectangle(cornerRadius: 8))
      .modifier(KeyboardFocusRing(cornerRadius: 8))
  }
}

/// Small square buttons for moving through a long list.
struct StepButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false
  var isCurrent = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.body.weight(isCurrent ? .semibold : .regular)).monospacedDigit()
      .foregroundStyle(isCurrent ? Color.white : isEnabled ? .primary : .secondary.opacity(0.5))
      .padding(.horizontal, 6).frame(minWidth: 30, minHeight: 30)
      .background(
        isCurrent ? Palette.accent : Color.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.14 : isHovered ? 0.07 : 0),
        in: RoundedRectangle(cornerRadius: 7))
      .contentShape(RoundedRectangle(cornerRadius: 7))
      .onHover { isHovered = $0 }
      .modifier(KeyboardFocusRing(cornerRadius: 7))
  }
}

struct TextButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  var color = Palette.accent

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(color.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.6 : 1))
      .contentShape(Rectangle())
      .modifier(KeyboardFocusRing(cornerRadius: 2))
  }
}

struct ProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.08))
        Capsule().fill(Palette.accent).frame(width: geometry.size.width * min(max(fraction, 0), 1))
      }
    }.frame(height: 6)
  }
}

func durationPhrase(_ seconds: TimeInterval, _ text: Localizer) -> String {
  if seconds < 60 { return text("less than a minute", "不到一分鐘") }
  if seconds < 90 * 60 {
    let minutes = Int((seconds / 60).rounded(.up))
    return minutes == 1 ? text("about 1 minute", "約 1 分鐘") : text("about \(minutes) minutes", "約 \(minutes) 分鐘")
  }
  let hours = max(2, Int((seconds / 3600).rounded()))
  return text("about \(hours) hours", "約 \(hours) 小時")
}

func fileCount(_ count: Int, _ text: Localizer) -> String {
  count == 1 ? text("1 file", "1 個檔案") : text("\(count) files", "\(count) 個檔案")
}

func pageCount(_ count: Int, _ text: Localizer) -> String {
  count == 1 ? text("1 page", "1 頁") : text("\(count) pages", "\(count) 頁")
}

/// Files, pages, or both, for the question before reading.
func readingAmount(_ estimate: ReadingEstimate, _ text: Localizer) -> String {
  switch (estimate.count, estimate.pagesToRecognize) {
  case (_, 0): fileCount(estimate.count, text)
  case (0, let pages): pageCount(pages, text)
  case (let files, let pages):
    text("\(fileCount(files, text)) and \(pageCount(pages, text))",
         "\(fileCount(files, text))和\(pageCount(pages, text))")
  }
}

/// Leaves out "Done" while pages are still being read.
func outcomePhrase(_ outcome: CheckOutcome, isStillReading: Bool, _ text: Localizer) -> String {
  if outcome.foundNothing { return text("No new files found.", "沒有新檔案。") }
  var parts = [String]()
  if outcome.added > 0 { parts.append(text("\(fileCount(outcome.added, text)) added", "新增 \(fileCount(outcome.added, text))")) }
  if outcome.changed > 0 { parts.append(text("\(fileCount(outcome.changed, text)) updated", "更新 \(fileCount(outcome.changed, text))")) }
  if outcome.removed > 0 { parts.append(text("\(fileCount(outcome.removed, text)) removed", "移除 \(fileCount(outcome.removed, text))")) }
  let changes = parts.joined(separator: text(", ", "，"))
  return isStillReading ? changes : text("Done: ", "完成：") + changes
}
