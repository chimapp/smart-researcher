import AppKit
import SwiftUI

private let chatGPTDownloadPage = URL(string: "https://chatgpt.com/download/")!

/// Labels in bold match the ChatGPT desktop app in the same language.
struct ConnectScreen: View {
  @ObservedObject var model: LibraryModel
  let text: Localizer
  @State private var copiedValue = ""
  @State private var isChatGPTInstalled: Bool

  @MainActor init(model: LibraryModel, text: Localizer, isChatGPTInstalled: Bool? = nil) {
    self.model = model
    self.text = text
    _isChatGPTInstalled = State(initialValue: isChatGPTInstalled ?? (LibraryModel.chatGPTApplication != nil))
  }

  private let serverName = "smart_researcher"
  private var helperPath: String { BundledHelpers.url(named: "smart-researcher").path }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 4) {
        Text(text("Connect ChatGPT", "連接 ChatGPT")).font(.title2.weight(.semibold))
        Text(text("Do this once. It takes about five minutes.", "只需設定一次，約五分鐘。"))
          .foregroundStyle(.secondary)
      }
      Card {
        step(1, text("Install the **ChatGPT** app and sign in.", "安裝 **ChatGPT** 程式並登入。"),
             detail: isChatGPTInstalled
               ? text("Installed. Sign in with your usual ChatGPT account.", "已安裝。請用你平常的 ChatGPT 帳戶登入。")
               : text("Download it, open the file, drag ChatGPT into Applications, then open it and sign in.",
                      "下載後打開檔案，把 ChatGPT 拖到「應用程式」，再開啟並登入。")) {
          if isChatGPTInstalled {
            Button(text("Open ChatGPT", "開啟 ChatGPT")) { LibraryModel.openChatGPT() }
              .buttonStyle(SecondaryButtonStyle())
          } else {
            Button(text("Download ChatGPT", "下載 ChatGPT")) { NSWorkspace.shared.open(chatGPTDownloadPage) }
              .buttonStyle(PrimaryButtonStyle())
          }
        }
        Divider()
        step(2, text("In ChatGPT, open **Settings**.", "在 ChatGPT 開啟 **設定**。"),
             detail: text("Press ⌘ and comma (⌘ ,) while ChatGPT is open.", "開啟 ChatGPT 後按 ⌘ 和逗號（⌘ ,）。")) {
          EmptyView()
        }
        Divider()
        step(3, text("In the left column, click **Plugins**.", "在左欄點選 **外掛程式**。"),
             detail: text("It is under Integrations.", "位於「整合」下方。")) { EmptyView() }
        Divider()
        step(4, text("Click **Add** at the top right, then **Add MCP server**.",
                     "點右上角的 **加入**，再點 **加入 MCP 伺服器**。"), detail: nil) { EmptyView() }
        Divider()
        step(5, text("Fill in two boxes, then click **Save**.", "填寫兩個欄位，然後點 **儲存**。"),
             detail: text("Keep the type on **STDIO**. Leave every other box empty.",
                          "類型保持 **STDIO**，其他欄位留空。")) { EmptyView() }
        VStack(spacing: 8) {
          valueRow(label: text("Name", "名稱"), value: serverName)
          valueRow(label: text("Command to launch", "啟動指令"), value: helperPath)
        }.padding(.leading, 44)
        Divider()
        step(6, text("Start a new chat and ask:", "開新對話並輸入："),
             detail: text("“Search my Academic Folder for …”", "「搜尋我的學術資料夾：⋯」")) { EmptyView() }
        // A rate-limited ChatGPT falls back to a model that ignores plugins and searches its own Library.
        Label(text("ChatGPT not using your folder? You may have reached ChatGPT’s limit. Try again later.",
                   "ChatGPT 沒有搜尋你的資料夾？可能已達使用上限，請稍後再試。"), systemImage: "info.circle")
          .font(.callout).foregroundStyle(.secondary).padding(.leading, 44)
      }
      connectionStatus
    }
    // ChatGPT may be installed while this tab is open.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      isChatGPTInstalled = LibraryModel.chatGPTApplication != nil
    }
  }

  private func step<Action: View>(
    _ number: Int, _ title: String, detail: String?, @ViewBuilder action: () -> Action
  ) -> some View {
    HStack(alignment: .center, spacing: 14) {
      Text("\(number)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.accent)
        .frame(width: 30, height: 30).background(Palette.accent.opacity(0.12), in: Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text(.init(title))
        if let detail { Text(.init(detail)).font(.callout).foregroundStyle(.secondary) }
      }
      Spacer(minLength: 12)
      action()
    }
  }

  private func valueRow(label: String, value: String) -> some View {
    HStack(spacing: 12) {
      Text(label).font(.callout.weight(.medium)).frame(width: 140, alignment: .leading)
      Text(value).font(.callout.monospaced()).lineLimit(1).truncationMode(.head).help(value)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(copiedValue == value ? text("Copied", "已複製") : text("Copy", "複製")) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(value, forType: .string) { copiedValue = value }
      }.buttonStyle(SecondaryButtonStyle())
    }
    .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
  }

  /// Two separate facts: whether the connector itself works, and whether ChatGPT has actually used it.
  private var connectionStatus: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Button(text("Test Connection", "測試連接")) { model.testConnector() }
          .buttonStyle(SecondaryButtonStyle()).disabled(model.connectorCheck == .checking)
        connectorResult
      }
      chatGPTUse
    }
  }

  @ViewBuilder private var connectorResult: some View {
    switch model.connectorCheck {
    case .checking:
      ProgressView().controlSize(.small)
    case .working:
      Label(text("Smart Researcher is ready for ChatGPT.", "Smart Researcher 已準備好給 ChatGPT 使用。"),
            systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
    case .failed:
      Label(text("Not working. See the message above.", "無法運作，請看上方訊息。"),
            systemImage: "xmark.circle.fill").foregroundStyle(Palette.warning)
    case nil:
      EmptyView()
    }
  }

  @ViewBuilder private var chatGPTUse: some View {
    if let lastToolRequest = model.lastToolRequest {
      Label(text("ChatGPT last searched your Academic Folder \(lastUsedPhrase(lastToolRequest)).",
                 "ChatGPT 上次搜尋你的學術資料夾：\(lastUsedPhrase(lastToolRequest))。"),
            systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
    } else if model.hasConnectedChatGPT {
      Label(text("Connected. ChatGPT has searched your Academic Folder.", "已連接，ChatGPT 已搜尋過你的學術資料夾。"),
            systemImage: "checkmark.circle.fill").foregroundStyle(Palette.accent)
    } else {
      Label(text("ChatGPT hasn’t searched your Academic Folder yet. If it doesn’t, quit ChatGPT and open it again.",
                 "ChatGPT 尚未搜尋你的學術資料夾。如果一直沒有，請結束 ChatGPT 後重新開啟。"),
            systemImage: "circle.dashed").foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func lastUsedPhrase(_ date: Date) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return text("today at \(time)", "今天 \(time)") }
    return date.formatted(date: .abbreviated, time: .shortened)
  }
}
