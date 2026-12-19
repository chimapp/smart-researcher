import SwiftUI

struct CheckSourceScreen: View {
  @ObservedObject var model: LibraryModel
  let text: Localizer
  @Binding var query: String
  @Binding var pageNumber: String

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var queryIsSourceID: Bool { trimmedQuery.count == 16 && trimmedQuery.allSatisfy(\.isHexDigit) }
  private var canFind: Bool {
    model.hasFolder && !trimmedQuery.isEmpty && (!queryIsSourceID || (Int(pageNumber) ?? 0) >= 1)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 10) {
        TextField(text("Source code from ChatGPT, or words to find", "ChatGPT 提供的來源編號，或要找的字詞"), text: $query)
          .textFieldStyle(.roundedBorder)
        if queryIsSourceID {
          Text(text("Page or section", "頁碼或段落")).foregroundStyle(.secondary)
          TextField("", text: $pageNumber).textFieldStyle(.roundedBorder).frame(width: 64)
        }
        Button(text("Find", "搜尋")) { model.find(trimmedQuery, page: Int(pageNumber) ?? 1) }
          .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(!canFind)
      }.controlSize(.large)
      if !model.hasFolder {
        emptyState(icon: "folder", message: text("Choose your academic folder in Library first.", "請先在「資料庫」選擇學術資料夾。"))
      } else if model.hasSearched && model.hits.isEmpty {
        emptyState(
          icon: "magnifyingglass",
          message: text("Nothing found. Check the code and page number.", "找不到結果，請檢查來源編號和頁碼。"))
      } else if model.hits.isEmpty {
        emptyState(
          icon: "doc.text.magnifyingglass",
          message: text("Paste the source code ChatGPT gave you to see the original page.",
                        "貼上 ChatGPT 提供的來源編號，即可查看原始頁面。"))
      }
      ForEach(model.hits) { hit in resultCard(hit) }
    }
  }

  private func emptyState(icon: String, message: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
      Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity).padding(.vertical, 48)
  }

  private func resultCard(_ hit: Hit) -> some View {
    Card {
      HStack(alignment: .firstTextBaseline) {
        Text(hit.title).font(.headline).lineLimit(2)
        Spacer()
        Text(locationLabel(hit, text))
          .font(.callout.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
          .background(Palette.accent.opacity(0.12), in: Capsule()).foregroundStyle(Palette.accent)
      }
      Text(String(hit.text.prefix(400))).lineLimit(4).foregroundStyle(.secondary).textSelection(.enabled)
      HStack {
        Button(hit.format.hasFixedPages ? text("View Page", "查看頁面") : text("View Section", "查看段落")) {
          model.showPreview(hit)
        }.buttonStyle(PrimaryButtonStyle())
        Button(openInViewerLabel(for: hit, text)) { model.openInDefaultViewer(hit) }
          .buttonStyle(SecondaryButtonStyle())
          .help(findInOriginalHint(hit, text))
      }
    }
  }
}

@MainActor func openInViewerLabel(for hit: Hit, _ text: Localizer) -> String {
  guard let viewer = LibraryModel.defaultViewerName(for: hit.format) else { return text("Open File", "開啟檔案") }
  return text("Open in \(viewer)", "用\(viewer)開啟")
}

func locationLabel(_ hit: Hit, _ text: Localizer) -> String {
  hit.format.hasFixedPages
    ? text("Page \(hit.page)", "第 \(hit.page) 頁") : text("Section \(hit.page)", "第 \(hit.page) 段")
}

/// Sections exist only in Smart Researcher, so the researcher finds the passage in the original by its chapter.
func findInOriginalHint(_ hit: Hit, _ text: Localizer) -> String {
  if hit.format.hasFixedPages {
    return text("Opens the whole file. Go to page \(hit.page).", "開啟整個檔案，請前往第 \(hit.page) 頁。")
  }
  if hit.pageLabel.isEmpty {
    return text("Opens the whole file. Search it for a phrase from the passage.", "開啟整個檔案，請搜尋段落中的字句。")
  }
  return text("Opens the whole file. Look in “\(hit.pageLabel)”.", "開啟整個檔案，請查看「\(hit.pageLabel)」。")
}

struct PagePreviewSheet: View {
  let preview: Preview
  let model: LibraryModel
  let text: Localizer

  private var previewCaption: String {
    let hit = preview.hit
    if hit.format.hasFixedPages {
      return text("Page \(hit.page) of the PDF file. The printed page number may differ.",
                  "PDF 檔案第 \(hit.page) 頁，書上印的頁碼可能不同。")
    }
    let chapter = hit.pageLabel.isEmpty ? "" : text(" in “\(hit.pageLabel)”", "，位於「\(hit.pageLabel)」")
    return text("Section \(hit.page)\(chapter). This file has no fixed pages; cite the chapter.",
                "第 \(hit.page) 段\(chapter)。這個檔案沒有固定頁碼，請引用章節。")
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(preview.hit.title).font(.headline).lineLimit(1)
          Text(previewCaption).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button(openInViewerLabel(for: preview.hit, text)) { model.openInDefaultViewer(preview.hit) }
          .buttonStyle(SecondaryButtonStyle())
        Button(text("Done", "完成")) { model.preview = nil }.buttonStyle(PrimaryButtonStyle())
          .keyboardShortcut(.cancelAction)
      }.padding(16)
      Divider()
      if preview.document != nil {
        PDFPageView(preview: preview)
      } else {
        ScrollView {
          Text(preview.hit.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
      }
    }
    .tint(Palette.accent)
    .frame(minWidth: 600, minHeight: 480)
    .frame(
      width: min(820, (NSScreen.main?.visibleFrame.width ?? 950) * 0.8),
      height: min(850, (NSScreen.main?.visibleFrame.height ?? 850) * 0.78))
  }
}
