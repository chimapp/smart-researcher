import AppKit
import SwiftUI

enum Section: Hashable { case library, connect, checkSource }

struct FolderChoice {
  let folder: URL
  let estimate: ReadingEstimate
  let notDownloaded: Int
  let freeBytes: Int64?
}

/// Shared by the window and the menu bar commands, so every action is reachable from the keyboard.
@MainActor final class WindowState: ObservableObject {
  @Published var section = Section.library
  @Published var query = ""
  @Published var pageNumber = ""
  @Published var confirmingRemoval = false
  @Published var confirmingUninstall = false
  @Published var uninstallNeedsTrash = false
  @Published var showsAdvancedOptions = false
  @Published var folderChoice: FolderChoice?

  func chooseFolder(for model: LibraryModel, _ text: Localizer) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = text("Choose", "選擇")
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    // The folder in use only needs a check; nothing is read again.
    if model.hasFolder, canonicalPath(folder) == model.folderPath { return model.chooseFolder(folder) }
    Task {
      let measured = await Task.detached { measureDocuments(in: folder) }.value
      let freeBytes = await Task.detached { freeSpaceForIndex() }.value
      folderChoice = FolderChoice(
        folder: folder, estimate: model.estimate(count: measured.count, bytes: measured.bytes),
        notDownloaded: measured.notDownloaded, freeBytes: freeBytes)
    }
  }
}

/// Below this, the folder dialog warns that reading may stop for lack of space.
private let lowFreeSpaceBytes: Int64 = 5_000_000_000

private let topOfWindow = "top"

struct MainWindow: View {
  @ObservedObject var model: LibraryModel
  @Binding var useChinese: Bool
  @ObservedObject var state: WindowState
  var version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

  private var text: Localizer { Localizer(useChinese: useChinese) }
  private var folderName: String { URL(fileURLWithPath: model.folderPath).lastPathComponent }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      ScrollViewReader { scrolling in
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            if let problem = model.problem {
              ProblemBanner(problem: problem, text: text) { model.problem = nil }
            }
            switch state.section {
            case .library:
              LibraryScreen(
                model: model, text: text, chooseFolder: { state.chooseFolder(for: model, text) },
                removeFolder: { state.confirmingRemoval = true }, showsAdvancedOptions: $state.showsAdvancedOptions)
            case .connect:
              ConnectScreen(model: model, text: text)
            case .checkSource:
              CheckSourceScreen(model: model, text: text, query: $state.query, pageNumber: $state.pageNumber) { sourceID in
                // The list is rebuilt first, so the position exists by the time it is scrolled to.
                DispatchQueue.main.async { scrolling.scrollTo(sourceID ?? topOfWindow, anchor: sourceID == nil ? .top : .center) }
              }
            }
          }
          .frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
          .padding(28).id(topOfWindow)
        }
        .background(Palette.page)
      }
    }
    .tint(Palette.accent)
    .modifier(Confirmations(model: model, state: state, text: text, folderName: folderName))
    .sheet(item: $model.preview) { preview in
      PagePreviewSheet(preview: preview, model: model, text: text)
    }
  }

  private var header: some View {
    VStack(spacing: 18) {
      HStack(spacing: 12) {
        Image(systemName: "books.vertical.fill").font(.system(size: 24)).foregroundStyle(.white)
          .frame(width: 46, height: 46).background(Palette.accent, in: RoundedRectangle(cornerRadius: 12))
        VStack(alignment: .leading, spacing: 3) {
          Text("Smart Researcher").font(.system(size: 24, weight: .semibold, design: .serif))
          Text(text("Your academic folder for ChatGPT", "讓 ChatGPT 搜尋你的學術資料夾")).foregroundStyle(.secondary)
        }
        Spacer()
        VStack(alignment: .trailing, spacing: 6) {
          Button(useChinese ? "English" : "繁體中文") { useChinese.toggle() }.buttonStyle(.borderless)
          if let version {
            Text(text("Version \(version)", "版本 \(version)")).font(.caption).foregroundStyle(.tertiary)
              .textSelection(.enabled)
          }
        }
      }
      Picker("", selection: $state.section) {
        Text(text("Library", "資料庫")).tag(Section.library)
        Text(text("Connect ChatGPT", "連接 ChatGPT")).tag(Section.connect)
        Text(text("Check a Source", "核對出處")).tag(Section.checkSource)
      }.labelsHidden().pickerStyle(.segmented)
    }
    .padding(.horizontal, 30).padding(.top, 20).padding(.bottom, 18)
  }

}

/// Every action that discards work or may run longer than a minute is confirmed here first.
private struct Confirmations: ViewModifier {
  @ObservedObject var model: LibraryModel
  @ObservedObject var state: WindowState
  let text: Localizer
  let folderName: String

  private func folderChoiceMessage(_ choice: FolderChoice) -> String {
    var lines = [
      text(
        "\(fileCount(choice.estimate.count, text)) found. Reading them takes \(durationPhrase(choice.estimate.seconds, text)).",
        "找到 \(fileCount(choice.estimate.count, text))，讀取需時\(durationPhrase(choice.estimate.seconds, text))。")
    ]
    if model.hasFolder {
      lines.append(
        text(
          "This replaces “\(folderName)”. If you choose that folder again later, it is read from the beginning.",
          "這會取代「\(folderName)」。之後若再選擇該資料夾，需要從頭讀取。"))
    }
    if choice.notDownloaded > 0 {
      lines.append(
        text(
          "\(choice.notDownloaded) items are stored online only and will be skipped. Download them to this Mac first.",
          "有 \(choice.notDownloaded) 個項目只存放在雲端，會被略過。請先下載到這部 Mac。"))
    }
    if let freeBytes = choice.freeBytes, freeBytes < lowFreeSpaceBytes {
      let free = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
      lines.append(
        text(
          "Only \(free) is free on this Mac. Reading stops if less than 1 GB is left.",
          "這部 Mac 只剩 \(free) 可用空間。少於 1 GB 時會停止讀取。"))
    }
    lines.append(
      text(
        "ChatGPT will be able to read these files when you ask. Choose only material you’re allowed to use.",
        "你提問時，ChatGPT 可以讀取這些檔案。請只選擇獲准使用的資料。"))
    return lines.joined(separator: "\n\n")
  }

  private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
  }

  func body(content: Content) -> some View {
    content
      .alert(
        text("Use “\(state.folderChoice?.folder.lastPathComponent ?? "")”?",
             "使用「\(state.folderChoice?.folder.lastPathComponent ?? "")」？"),
        isPresented: isPresented($state.folderChoice), presenting: state.folderChoice
      ) { choice in
        Button(text("Use Folder", "使用資料夾")) { model.chooseFolder(choice.folder) }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: { choice in
        Text(folderChoiceMessage(choice))
      }
      .alert(
        text("Read \(model.readingToConfirm.map { readingAmount($0, text) } ?? "")?",
             "讀取 \(model.readingToConfirm.map { readingAmount($0, text) } ?? "")？"),
        isPresented: isPresented($model.readingToConfirm), presenting: model.readingToConfirm
      ) { _ in
        Button(text("Start Reading", "開始讀取")) { model.startPendingReading() }
        Button(text("Not Now", "稍後"), role: .cancel) {}
      } message: { waiting in
        Text(
          text(
            "This takes \(durationPhrase(waiting.seconds, text)). You can keep working, and you can pause at any time.",
            "需時\(durationPhrase(waiting.seconds, text))。期間可以繼續工作，也可以隨時暫停。"))
      }
      .alert(
        text("Read all files again?", "重新讀取所有檔案？"),
        isPresented: isPresented($model.fullRereadToConfirm), presenting: model.fullRereadToConfirm
      ) { _ in
        Button(text("Read Again", "重新讀取")) { model.repairIndex() }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: { estimate in
        Text(
          text(
            "Only needed if search results look wrong. This takes \(durationPhrase(estimate.seconds, text)) for \(fileCount(estimate.count, text)). Your files are not changed.",
            "只有在搜尋結果不正確時才需要。\(fileCount(estimate.count, text))需時\(durationPhrase(estimate.seconds, text))，檔案不會被改動。"))
      }
      .alert(
        text("Turn on reference search?", "開啟出處搜尋？"),
        isPresented: isPresented($model.subjectPackToConfirm), presenting: model.subjectPackToConfirm
      ) { request in
        Button(text("Turn On", "開啟")) { model.switchSubjectPack(request.packID, on: true) }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: { request in
        Text(
          text(
            "Finding references in your files takes \(durationPhrase(request.seconds, text)). Your files are not changed.",
            "在檔案中找出處需時\(durationPhrase(request.seconds, text))，檔案不會被改動。"))
      }
      .alert(
        text("Read PDFs marked “no copying”?", "讀取標示為不可複製的 PDF？"), isPresented: $model.confirmingCopyRestricted
      ) {
        Button(text("Read", "讀取")) { model.switchCopyRestrictedReading(on: true) }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: {
        Text(
          text(
            "These PDFs open normally, but the publisher marked them as not for copying. Continue only if your use is allowed, such as for your own research.\n\nChatGPT will be able to read them when you ask. Your files are not changed. You can turn this off in Advanced options.",
            "這些 PDF 可以正常開啟，但出版商標示為不可複製。請只在你的用途獲准時繼續，例如個人研究。\n\n你提問時，ChatGPT 可以讀取這些檔案。檔案不會被改動。你可以在「進階選項」中關閉。"))
      }
      .alert(text("Uninstall Smart Researcher?", "解除安裝 Smart Researcher？"), isPresented: $state.confirmingUninstall) {
        Button(text("Uninstall", "解除安裝"), role: .destructive) {
          Task {
            let movedToTrash = await model.uninstall()
            if movedToTrash == true {
              NSApp.terminate(nil)
            } else if movedToTrash == false {
              state.uninstallNeedsTrash = true
            }
          }
        }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: {
        Text(
          text(
            "First, in ChatGPT open Settings → Plugins → MCPs and delete smart_researcher.\n\nThen click Uninstall. Smart Researcher removes everything it saved on this Mac, moves itself to the Trash and quits. Your files are not deleted.",
            "請先在 ChatGPT 開啟「設定 → 外掛程式 → MCP」，點 smart_researcher，再按「解除安裝」。\n\n然後按「解除安裝」。Smart Researcher 會移除它在這部 Mac 上保存的所有資料，把自己移到垃圾桶並結束。你的檔案不會被刪除。"))
      }
      .alert(text("One step left", "還差一個步驟"), isPresented: $state.uninstallNeedsTrash) {
        Button(text("Show App in Finder", "在 Finder 中顯示程式")) {
          NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
          NSApp.terminate(nil)
        }
        Button(text("Quit", "結束"), role: .cancel) { NSApp.terminate(nil) }
      } message: {
        Text(
          text(
            "Everything Smart Researcher saved is removed. Drag Smart Researcher from your Applications folder to the Trash.",
            "Smart Researcher 保存的資料已全部移除。請把 Smart Researcher 從「應用程式」資料夾拖到垃圾桶。"))
      }
      .alert(text("Remove “\(folderName)”?", "移除「\(folderName)」？"), isPresented: $state.confirmingRemoval) {
        Button(text("Remove", "移除"), role: .destructive) { model.chooseFolder(nil) }
        Button(text("Cancel", "取消"), role: .cancel) {}
      } message: {
        Text(
          text(
            "Your files are not deleted. ChatGPT just won’t be able to search them anymore. If you choose this folder again later, it is read from the beginning.",
            "你的檔案不會被刪除，只是 ChatGPT 將無法再搜尋它們。之後若再選擇這個資料夾，需要從頭讀取。"))
      }
  }
}
