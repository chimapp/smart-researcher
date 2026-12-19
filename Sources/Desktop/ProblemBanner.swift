import AppKit
import SwiftUI

struct PlainProblem {
  let message: String
  let nextStep: String
}

/// What each error means for the researcher and what they can do. Wording never names internals.
func plainProblem(for code: ErrorCode, _ text: Localizer) -> PlainProblem {
  switch code {
  case .cannotProtectData:
    PlainProblem(
      message: text("Smart Researcher can’t save its data on this Mac.", "Smart Researcher 無法在這部 Mac 上儲存資料。"),
      nextStep: text("Restart your Mac and open Smart Researcher again.", "請重新啟動 Mac，再開啟 Smart Researcher。"))
  case .cannotOpenIndex, .databaseFailed:
    PlainProblem(
      message: text("Smart Researcher’s saved copy of your files couldn’t be read.", "無法讀取 Smart Researcher 保存的檔案內容。"),
      nextStep: text("From the Library menu at the top of the screen, choose Read All Files Again.",
                     "在螢幕頂端的「資料庫」選單中選擇「重新讀取所有檔案」。"))
  case .indexBusy:
    PlainProblem(
      message: text("Smart Researcher is busy with your files.", "Smart Researcher 正在處理你的檔案。"),
      nextStep: text("Wait a moment and try again.", "請稍等片刻再試。"))
  case .updateUnfinished:
    PlainProblem(
      message: text("Smart Researcher needs to finish an update.", "Smart Researcher 需要完成更新。"),
      nextStep: text("Quit Smart Researcher and open it again.", "請結束 Smart Researcher 後重新開啟。"))
  case .cannotRemoveData:
    PlainProblem(
      message: text("Smart Researcher couldn’t remove all of its data.", "Smart Researcher 無法移除所有資料。"),
      nextStep: text("Quit Smart Researcher, open it again and try once more.", "請結束 Smart Researcher，重新開啟後再試一次。"))
  case .connectorNotResponding:
    PlainProblem(
      message: text("The connection for ChatGPT isn’t working.", "給 ChatGPT 使用的連接沒有回應。"),
      nextStep: text(
        "Move Smart Researcher to Applications, open it from there and test again.",
        "請把 Smart Researcher 移到「應用程式」，從那裡開啟後再測試一次。"))
  case .noFolder:
    PlainProblem(
      message: text("No academic folder is chosen yet.", "尚未選擇學術資料夾。"),
      nextStep: text("On the Library tab, click Choose Folder.", "在「資料庫」分頁按「選擇資料夾」。"))
  case .folderUnavailable:
    PlainProblem(
      message: text("Your academic folder can’t be found.", "找不到你的學術資料夾。"),
      nextStep: text(
        "It may have been moved or renamed, or its drive isn’t connected. Connect the drive, or click Change Folder.",
        "資料夾可能已被移動、改名，或所在的磁碟未連接。請連接磁碟，或按「更換資料夾」。"))
  case .folderNotAllowed:
    PlainProblem(
      message: text("This folder can’t be used.", "無法使用這個資料夾。"),
      nextStep: text(
        "Choose a folder that holds only your books and articles, not your whole home folder.",
        "請選擇只存放書籍和文章的資料夾，而不是整個個人資料夾。"))
  case .diskAlmostFull:
    PlainProblem(
      message: text("Your Mac is almost full, so reading stopped.", "Mac 儲存空間快滿了，所以停止讀取。"),
      nextStep: text("Free up at least 1 GB. Reading continues by itself.", "請清出至少 1 GB 空間，讀取會自動繼續。"))
  case .sourceChanged:
    PlainProblem(
      message: text("This file has changed or moved since it was read.", "這個檔案在讀取後已被修改或移動。"),
      nextStep: text("On the Library tab, click Check for New Files, then search again.",
                     "在「資料庫」分頁按「檢查新檔案」，然後再搜尋一次。"))
  case .invalidSourceID:
    PlainProblem(
      message: text("That source code isn’t valid.", "來源編號不正確。"),
      nextStep: text("Copy the 16-character code from ChatGPT again.", "請從 ChatGPT 重新複製 16 個字元的編號。"))
  case .pageUnavailable:
    PlainProblem(
      message: text("That page can’t be shown.", "無法顯示該頁。"),
      nextStep: text("Check the page number, or search for the passage instead.", "請檢查頁碼，或改為搜尋該段文字。"))
  case .cannotOpenFile:
    PlainProblem(
      message: text("The file couldn’t be opened.", "無法開啟這個檔案。"),
      nextStep: text("Make sure the file is still in your folder and opens in Preview.", "請確認檔案仍在資料夾中，並可用「預覽程式」開啟。"))
  case .invalidSearch:
    PlainProblem(
      message: text("Nothing to search for.", "沒有可搜尋的內容。"),
      nextStep: text("Type one to twenty words.", "請輸入一至二十個字詞。"))
  case .unknownReference:
    PlainProblem(
      message: text("That reference wasn’t recognized.", "無法辨識這個出處。"),
      nextStep: text("Search with words from the passage instead.", "請改用段落中的字詞搜尋。"))
  case .subjectSearchOff:
    PlainProblem(
      message: text("This kind of reference search is off.", "這類出處搜尋尚未開啟。"),
      nextStep: text("Turn it on in Library › Advanced options.", "請在「資料庫 › 進階選項」開啟。"))
  case .invalidToolRequest, .unexpected:
    PlainProblem(
      message: text("Something went wrong.", "發生了問題。"),
      nextStep: text("Try again. If it keeps happening, send the error code to your helper.",
                     "請再試一次。如果問題持續，請把錯誤代碼告訴協助你的人。"))
  }
}

struct ProblemBanner: View {
  let problem: LibraryError
  let text: Localizer
  let dismiss: () -> Void
  @State private var copied = false

  var body: some View {
    let plain = plainProblem(for: problem.code, text)
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(Palette.warning)
      VStack(alignment: .leading, spacing: 6) {
        Text(plain.message).font(.headline)
        Text(plain.nextStep).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 12) {
          Text(text("Error code", "錯誤代碼") + " " + problem.code.rawValue)
            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
          Button(copied ? text("Copied", "已複製") : text("Copy Details", "複製詳細資料")) {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(supportReport(for: problem), forType: .string)
          }.buttonStyle(TextButtonStyle()).font(.caption)
        }
      }
      Spacer(minLength: 8)
      Button(action: dismiss) { Image(systemName: "xmark").foregroundStyle(.secondary) }
        .buttonStyle(.borderless).help(text("Dismiss", "關閉"))
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.warning.opacity(0.3)))
  }
}

/// What the researcher pastes to the developer. The home folder is shortened so the report holds no account name.
func supportReport(for problem: LibraryError) -> String {
  let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
  let home = FileManager.default.homeDirectoryForCurrentUser.path
  let detail = problem.detail.replacingOccurrences(of: home, with: "~")
  return [
    "Smart Researcher \(version)",
    "Code: \(problem.code.rawValue)",
    "Time: \(ISO8601DateFormatter().string(from: Date()))",
    "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
    "Message: \(problem.message)",
    detail.isEmpty ? nil : "Detail: \(detail)",
  ].compactMap { $0 }.joined(separator: "\n")
}
